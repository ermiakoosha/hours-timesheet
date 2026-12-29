import Foundation
import Security

/// Talks to Supabase: sign in, refresh, and read/write rows as the signed-in
/// person. No SDK — it is a REST API and URLSession covers it.
///
/// The publishable key below is public by design; it ships in the website too.
/// What protects the data is row-level security in the database, not secrecy.
public enum SupabaseConfig {
    public static let url = "https://YOUR-PROJECT.supabase.co"
    public static let anonKey = "YOUR-PUBLISHABLE-KEY"
}

public struct SupabaseSession: Codable, Equatable {
    public var accessToken: String
    public var refreshToken: String
    public var userID: String
    public var email: String
}

public enum SupabaseError: LocalizedError {
    case message(String)
    /// The server looked at the login and refused it. Only this signs you out.
    case loginRejected
    /// Nothing reached the server, or it was having a bad moment. Try later.
    case unreachable
    /// The one-time database update has not been run yet.
    case needsDatabaseUpdate
    case notSignedIn
    case notAMember

    public var errorDescription: String? {
        switch self {
        case .message(let m): return m
        case .loginRejected: return "Your sign-in has expired. Sign in again to keep syncing."
        case .unreachable: return "Can't reach the server. Your changes are saved here and will go up when it is back."
        case .needsDatabaseUpdate: return "The database needs its one-time update first (cloud/schema-05-records.sql)."
        case .notSignedIn: return "You are not signed in."
        case .notAMember: return "This account has not been given access yet."
        }
    }
}

/// Tokens live in the Keychain, not a plist. They grant access to the account
/// until revoked, so they belong somewhere the operating system protects.
struct TokenStore {
    private static let service = "com.example.hours"
    /// Namespaced, so the networked checks cannot sign themselves into the
    /// real app's Keychain slot — and cannot leave a dead session behind when
    /// they delete their throwaway account.
    let namespace: String
    /// Off for the checks, which must leave nothing behind on the machine.
    var persists = true
    private var account: String { "supabase-session-\(namespace)" }

    /// Returns false when the Keychain would not take it. That matters: the
    /// server retires each refresh token as it is used, so failing to store the
    /// new one means being signed out the next time the app opens.
    @discardableResult
    func save(_ session: SupabaseSession?) -> Bool {
        guard persists else { return true }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: Self.service,
                                    kSecAttrAccount as String: account]
        guard let session, let data = try? JSONEncoder().encode(session) else {
            SecItemDelete(query as CFDictionary)
            return true
        }
        let values: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        if SecItemUpdate(query as CFDictionary, values as CFDictionary) == errSecSuccess { return true }
        SecItemDelete(query as CFDictionary)
        return SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    func load() -> SupabaseSession? {
        guard persists else { return nil }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: Self.service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(SupabaseSession.self, from: data)
    }
}

public actor SupabaseClient {
    private var session: SupabaseSession?
    private let base: URL
    nonisolated let liveURL: URL
    private let tokens: TokenStore

    public init(namespace: String = "app", url: String = SupabaseConfig.url, persists: Bool = true) {
        base = URL(string: url)!
        liveURL = URL(string: "ws" + url.dropFirst(4)
            + "/realtime/v1/websocket?apikey=\(SupabaseConfig.anonKey)&vsn=1.0.0")!
        tokens = TokenStore(namespace: namespace, persists: persists)
        session = tokens.load()
    }

    public var currentSession: SupabaseSession? { session }
    public var isSignedIn: Bool { session != nil }

    // MARK: Auth

    private struct TokenResponse: Decodable {
        struct User: Decodable { let id: String; let email: String? }
        let access_token: String?
        let refresh_token: String?
        let user: User?
        let msg: String?
        let error_description: String?
        let error: String?
    }

    private func authRequest(_ path: String, body: [String: String]) async throws -> SupabaseSession {
        // Must not go through appendingPathComponent: it percent-encodes the
        // "?", so "token?grant_type=password" becomes part of the path and the
        // grant type is lost. Sign-up has no query and worked; every password
        // sign-in and every token refresh silently did not.
        let parts = path.split(separator: "?", maxSplits: 1)
        var req = URLRequest(url: url(String(parts[0]),
                                      query: parts.count > 1 ? String(parts[1]) : nil))
        req.httpMethod = "POST"
        req.setValue(SupabaseConfig.anonKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await reach(req)
        let decoded = try? JSONDecoder().decode(TokenResponse.self, from: data)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0

        guard code < 300, let token = decoded?.access_token,
              let refresh = decoded?.refresh_token, let user = decoded?.user else {
            if code >= 500 || code == 429 || code == 0 { throw SupabaseError.unreachable }
            throw SupabaseError.message(decoded?.error_description ?? decoded?.msg
                ?? decoded?.error ?? "Sign-in failed (\(code)).")
        }
        let s = SupabaseSession(accessToken: token, refreshToken: refresh,
                                userID: user.id, email: user.email ?? "")
        session = s
        tokens.save(s)
        return s
    }

    public func signIn(email: String, password: String) async throws -> SupabaseSession {
        try await authRequest("auth/v1/token?grant_type=password",
                              body: ["email": email, "password": password])
    }

    public func signUp(email: String, password: String) async throws -> SupabaseSession {
        try await authRequest("auth/v1/signup", body: ["email": email, "password": password])
    }

    public func signOut() {
        session = nil
        tokens.save(nil)
    }

    /// Callable without awaiting the actor, for teardown paths.
    public nonisolated func signOutSync() {
        Task { await self.signOut() }
    }

    /// The refresh in progress, shared by everyone who needs one. The server
    /// treats a refresh token used twice as stolen and revokes the login, so
    /// two requests expiring together must not each spend it.
    private var refreshing: Task<SupabaseSession, Error>?

    private func refreshSession() async throws {
        if let refreshing { _ = try await refreshing.value; return }
        guard let refresh = session?.refreshToken else { throw SupabaseError.notSignedIn }
        let task = Task { try await self.authRequest("auth/v1/token?grant_type=refresh_token",
                                                     body: ["refresh_token": refresh]) }
        refreshing = task
        defer { refreshing = nil }
        do { _ = try await task.value }
        catch SupabaseError.unreachable {
            // Wi-Fi dropping as the lid opens is not a reason to sign you out.
            // It used to be, silently, and that is how sync stopped for weeks.
            throw SupabaseError.unreachable
        } catch {
            signOut()
            throw SupabaseError.loginRejected
        }
    }

    /// One request, with every way of not getting through folded into one error.
    private func reach(_ req: URLRequest) async throws -> (Data, URLResponse) {
        var r = req
        r.timeoutInterval = 20
        do { return try await URLSession.shared.data(for: r) }
        catch { throw SupabaseError.unreachable }
    }

    /// Changes the signed-in person's password.
    public func updatePassword(_ password: String) async throws {
        var req = URLRequest(url: url("auth/v1/user"))
        req.httpMethod = "PUT"
        req.httpBody = try JSONSerialization.data(withJSONObject: ["password": password])
        _ = try await send(req)
    }

    // MARK: REST

    private func send(_ req: URLRequest, retry: Bool = true) async throws -> (Data, HTTPURLResponse) {
        guard let token = session?.accessToken else { throw SupabaseError.notSignedIn }
        var r = req
        r.setValue(SupabaseConfig.anonKey, forHTTPHeaderField: "apikey")
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let (data, response) = try await reach(r)
        let http = response as! HTTPURLResponse
        // An expired access token is routine, not a failure. If somebody else
        // already refreshed while this was in the air, just use the new one.
        if http.statusCode == 401, retry {
            if session?.accessToken == token { try await refreshSession() }
            return try await send(req, retry: false)
        }
        guard http.statusCode < 300 else {
            if http.statusCode >= 500 || http.statusCode == 429 { throw SupabaseError.unreachable }
            if http.statusCode == 404, String(decoding: data, as: UTF8.self).contains("PGRST205") {
                throw SupabaseError.needsDatabaseUpdate
            }
            throw SupabaseError.message("\(http.statusCode): \(String(decoding: data, as: UTF8.self).prefix(200))")
        }
        return (data, http)
    }

    private func url(_ path: String, query: String? = nil) -> URL {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if let query { c.query = query }
        return c.url!
    }

    /// Throws when it could not ask. "Could not ask" is not "no".
    public func isMember() async throws -> Bool {
        let req = URLRequest(url: url("rest/v1/members", query: "select=user_id"))
        let (data, _) = try await send(req)
        let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        return (rows?.count ?? 0) > 0
    }

    public enum RedeemResult { case accepted, rejected, sessionInvalid }

    public func redeemInvite(code: String) async -> RedeemResult {
        var req = URLRequest(url: url("rest/v1/rpc/redeem_invite"))
        req.httpMethod = "POST"
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["p_code": code])
        do {
            let (data, _) = try await send(req)
            let body = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return body == "true" ? .accepted : .rejected
        } catch {
            // The account behind this token is gone or the token is dead.
            // Telling someone to check the code with their manager would send
            // them chasing a problem that is not theirs.
            return .sessionInvalid
        }
    }

    /// Removes the account and everything in it. Used by the checks to clean
    /// up after themselves, and available to a person who wants to leave.
    public func deleteAccount() async {
        var req = URLRequest(url: url("rest/v1/rpc/delete_own_account"))
        req.httpMethod = "POST"
        req.httpBody = Data("{}".utf8)
        _ = try? await send(req)
        signOut()
    }

    // MARK: Records

    /// Everything numbered after `rev`, oldest first. Fetched in pages, and all
    /// of them before returning, because a day may be numbered lower than the
    /// employer it belongs to.
    func fetchRecords(after rev: Int64) async throws -> (rows: [CloudSync.Row], last: Int64) {
        let page = 1000
        var out: [CloudSync.Row] = [], last = rev
        while true {
            let req = URLRequest(url: url("rest/v1/records",
                query: "select=kind,id,data,deleted_at,updated_at,rev&rev=gt.\(last)&order=rev.asc&limit=\(page)"))
            let (data, _) = try await send(req)
            let got = try JSONDecoder().decode([CloudSync.Lenient].self, from: data)
            out += got.compactMap(\.row)
            last = max(last, got.map(\.rev).max() ?? last)
            if got.count < page { return (out, last) }
        }
    }

    /// Sends rows in one request — all stored or none — and returns them as the
    /// server now has them.
    func pushRecords(_ rows: [CloudSync.Row]) async throws -> [CloudSync.Row] {
        guard let userID = session?.userID else { throw SupabaseError.notSignedIn }
        var req = URLRequest(url: url("rest/v1/records", query: "on_conflict=user_id,kind,id"))
        req.httpMethod = "POST"
        req.setValue("resolution=merge-duplicates,return=representation", forHTTPHeaderField: "Prefer")
        req.httpBody = try JSONEncoder().encode(rows.map { r in var r = r; r.userID = userID; return r })
        let (data, _) = try await send(req)
        return try JSONDecoder().decode([CloudSync.Lenient].self, from: data).compactMap(\.row)
    }
}
