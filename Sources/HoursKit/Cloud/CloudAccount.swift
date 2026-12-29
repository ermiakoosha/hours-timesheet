import Foundation
import SwiftUI
import AppKit

/// Ties the account to the local store. The local file stays the working copy,
/// so the app is fully usable with no network; the account is somewhere it
/// syncs to, not something it depends on.
@MainActor
public final class CloudAccount: ObservableObject {

    public enum State: Equatable {
        case signedOut
        case needsInvite(email: String)
        case ready(email: String)
    }

    @Published public private(set) var state: State = .signedOut
    @Published public private(set) var status: String = ""
    @Published public private(set) var busy = false
    /// Not published: it moves every few seconds and nothing should redraw for it.
    public private(set) var lastSyncedAt: Date?
    @Published public private(set) var lastError: String?
    /// True when the password used to sign in would not be allowed today, so
    /// the app can say so instead of leaving someone on it.
    @Published public private(set) var signedInWithWeakPassword = false

    private let client: SupabaseClient
    private weak var store: StoreController?
    private var autoSync: Timer?
    private lazy var live = LiveLine(client: client,
        onChange: { [weak self] in Task { await self?.syncNow() } },
        onState: { [weak self] _ in self?.startTimer() })
    /// Whether the server is telling this Mac about changes as they happen.
    public var isLive: Bool { live.isUp }
    private var soon: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    /// How far through the server's changes this run of the app has read. Not
    /// saved: every launch starts by comparing everything, which heals any
    /// disagreement however it came about.
    private var cursor: Int64 = 0
    /// Whether everything on the server has been compared with this Mac yet.
    /// Not the same as `cursor > 0`: an empty account has nothing to number.
    private var compared = false
    private var running = false
    private var runAgain = false

    /// Changes made here that the server does not have yet.
    @Published public private(set) var waiting = 0

    /// Remembered so that losing the sign-in can be said out loud. An app that
    /// was syncing and has stopped is not the same as one that never was.
    private let rememberKey: String
    @Published public private(set) var signInLapsed = false

    public init(namespace: String = "app", url: String = SupabaseConfig.url, persists: Bool = true) {
        client = SupabaseClient(namespace: namespace, url: url, persists: persists)
        rememberKey = "hours.sync.email.\(namespace)"
        self.persists = persists
    }
    private let persists: Bool

    private var rememberedEmail: String? {
        get { persists ? UserDefaults.standard.string(forKey: rememberKey) : nil }
        set { if persists { UserDefaults.standard.set(newValue, forKey: rememberKey) } }
    }

    public func attach(to store: StoreController) {
        self.store = store
        // Your edits go up a moment after you make them, not on a timer.
        store.onUnsentChange = { [weak self] in self?.syncSoon() }
        // Opening the lid or coming back to the app is when you look at it.
        let wake = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.syncSoon(after: 3); self?.live.nudge() }
        }
        let active = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.syncSoon(after: 0.1); self?.live.nudge() }
        }
        observers = [wake, active]
        Task { await restore() }
    }

    private func becomeReady(_ email: String) {
        if state != .ready(email: email) { state = .ready(email: email) }
        rememberedEmail = email
        signInLapsed = false
        cursor = 0
        compared = false
        startAutoSync()
    }

    /// Picks up a session saved in the Keychain from a previous run.
    private func restore() async {
        guard let session = await client.currentSession else {
            signInLapsed = rememberedEmail != nil
            return
        }
        // A saved session was a member's when it was saved. Being offline at
        // launch must not send you to the invite-code screen.
        do {
            if try await client.isMember() {
                becomeReady(session.email)
                await syncNow()
            } else {
                state = .needsInvite(email: session.email)
            }
        } catch SupabaseError.unreachable {
            becomeReady(session.email)
            note(SupabaseError.unreachable)
        } catch {
            lapse(error)
        }
    }

    private func lapse(_ error: Error) {
        stopAutoSync()
        state = .signedOut
        signInLapsed = true
        lastError = error.localizedDescription
        status = "Not syncing"
    }

    // MARK: Account

    /// The sign-in window, and which half of it is showing. Nil when closed.
    public enum Door: String, Identifiable { case signIn, create; public var id: String { rawValue } }
    @Published public var door: Door?

    /// Opens an account that already exists. It never makes one: a mistyped
    /// address has to say so, not hand you an empty account.
    public func signIn(email: String, password: String) async {
        // No password rules here on purpose. Whatever you already have is what
        // you have; refusing it at the door locks you out of your own account.
        await enter("Signing in…", email: email, password: password) {
            try await self.client.signIn(email: email, password: password)
        }
    }

    /// Makes a new account. The password rules belong here, where one is chosen.
    public func createAccount(email: String, password: String) async {
        if let problem = Self.passwordProblem(password, email: email) { lastError = problem; return }
        await enter("Creating your account…", email: email, password: password) {
            try await self.client.signUp(email: email, password: password)
        }
    }

    public func clearError() { lastError = nil }

    nonisolated static func plain(_ message: String) -> String {
        let m = message.lowercased()
        if m.contains("invalid login") { return "No account matches that email and password. Check both, or choose Create account if you're new." }
        if m.contains("already registered") { return "That email already has an account. Sign in instead." }
        return message
    }

    private func enter(_ doing: String, email: String, password: String,
                       _ request: () async throws -> SupabaseSession) async {
        busy = true; lastError = nil; status = doing
        defer { busy = false }
        do {
            let session = try await request()
            signedInWithWeakPassword = Self.passwordProblem(password, email: email) != nil
            if try await client.isMember() {
                becomeReady(session.email)
                await syncNow()
            } else {
                state = .needsInvite(email: session.email)
                status = ""
            }
        } catch {
            lastError = Self.plain(error.localizedDescription)
            status = ""
        }
    }

    public func redeem(code: String) async {
        busy = true; lastError = nil; status = "Checking the code…"
        defer { busy = false }
        switch await client.redeemInvite(code: code) {
        case .accepted:
            let email = await client.currentSession?.email ?? ""
            becomeReady(email)
            await syncNow()
        case .rejected:
            lastError = "That code was not accepted. Check it with your manager."
            status = ""
        case .sessionInvalid:
            // Stale sign-in — the account is gone or the token expired. Clear
            // it rather than blaming the code.
            signOut()
            lastError = "That sign-in is no longer valid. Please sign in again."
        }
    }

    public func signOut() {
        stopAutoSync()
        client.signOutSync()
        rememberedEmail = nil
        signInLapsed = false
        state = .signedOut
        status = ""
        lastError = nil
        lastSyncedAt = nil
    }

    /// Only for the networked checks, which must not leave accounts behind.
    public func deleteAccountForTesting() async {
        await client.deleteAccount()
        stopAutoSync()
        state = .signedOut
    }

    /// An invite code is handed to every member of staff, so it must never also
    /// be somebody's password — anyone holding the code could sign in as them.
    public nonisolated static func looksLikeInviteCode(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces).uppercased()
        guard t.hasPrefix("HR-") else { return false }
        let rest = t.dropFirst(3)
        return rest.count >= 6 && rest.allSatisfy { $0.isNumber || ($0.isLetter && $0.isUppercase) }
    }

    public nonisolated static func passwordProblem(_ password: String,
                                                   email: String? = nil) -> String? {
        if looksLikeInviteCode(password) {
            return "That looks like an invite code. Your whole team is given that code, "
                 + "so it cannot also be your password — choose something only you know."
        }
        if password.count < 8 { return "Use at least 8 characters." }
        return nil
    }

    public func changePassword(to password: String) async -> String? {
        let email = await client.currentSession?.email
        if let problem = Self.passwordProblem(password, email: email) { return problem }
        do {
            try await client.updatePassword(password)
            signedInWithWeakPassword = false
            return nil
        } catch { return error.localizedDescription }
    }

    // MARK: Sync

    /// Several edits in a row become one request.
    private func syncSoon(after delay: Double = 0.2) {
        guard case .ready = state else { return }
        soon?.cancel()
        soon = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    /// One cycle: take what is new, then send what is unsent. Never two at
    /// once — a request that arrives mid-cycle runs one more afterwards, so an
    /// edit made at the wrong moment still goes straight up.
    public func syncNow() async {
        if running { runAgain = true; return }
        running = true
        defer { running = false }
        repeat {
            runAgain = false
            await cycle()
        } while runAgain
    }

    private func cycle() async {
        guard case .ready = state, let store,
              let userID = await client.currentSession?.userID else { return }
        do {
            let complete = !compared
            let got = try await client.fetchRecords(after: cursor)
            let took = store.applyRemote(got.rows, complete: complete, accountID: userID)
            cursor = max(cursor, got.last)
            compared = true

            let sending = store.unsentRows()
            var start = 0
            while start < sending.count {
                let batch = Array(sending[start..<min(start + 400, sending.count)])
                store.confirmSent(batch, saved: try await client.pushRecords(batch))
                start += batch.count
            }

            lastSyncedAt = Date()
            set(\.lastError, nil)
            set(\.waiting, store.unsentRows().count)
            if took > 0 || !sending.isEmpty { set(\.status, "Synced \(took) in, \(sending.count) out") }
            else { set(\.status, "Up to date") }
        } catch SupabaseError.loginRejected {
            lapse(SupabaseError.loginRejected)
        } catch SupabaseError.notSignedIn {
            lapse(SupabaseError.loginRejected)
        } catch {
            note(error)
        }
    }

    private func note(_ error: Error) {
        set(\.lastError, error.localizedDescription)
        set(\.status, "Not synced")
        set(\.waiting, store?.unsentRows().count ?? 0)
    }

    /// Publishing an unchanged value still redraws the window.
    private func set<T: Equatable>(_ path: ReferenceWritableKeyPath<CloudAccount, T>, _ value: T) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    private func startAutoSync() {
        startTimer()
        Task {
            guard let id = await client.currentSession?.userID, case .ready = state else { return }
            live.open(userID: id)
        }
    }

    /// With the live line up, the regular check is only a safety net.
    private func startTimer() {
        autoSync?.invalidate()
        guard case .ready = state else { return }
        let t = Timer(timeInterval: live.isUp ? 30 : 5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.syncNow() }
        }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        autoSync = t
    }

    private func stopAutoSync() {
        live.close()
        autoSync?.invalidate()
        autoSync = nil
    }
}
