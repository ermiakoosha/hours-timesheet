import Foundation

/// A line held open to the account. The server says "something changed" the
/// moment another device writes, and that is all it is used for: the change
/// itself is still fetched by the ordinary sync. If the line drops nothing is
/// lost; the regular checks carry on. The website's twin is web/site/live.js.
@MainActor
final class LiveLine {
    private let client: SupabaseClient
    private let onChange: () -> Void
    private let onState: (Bool) -> Void
    private let topic = "realtime:hours"

    private var userID: String?
    private var socket: URLSessionWebSocketTask?
    private var beat: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var tries = 0
    private var ref = 0
    private var answered = true
    private(set) var isUp = false

    init(client: SupabaseClient, onChange: @escaping () -> Void, onState: @escaping (Bool) -> Void) {
        self.client = client; self.onChange = onChange; self.onState = onState
    }

    func open(userID: String) {
        guard self.userID != userID else { return }
        self.userID = userID
        tries = 0
        connect()
    }

    /// Awake again or in front again: no reason to sit out the wait.
    func nudge() {
        guard userID != nil, socket == nil else { return }
        tries = 0
        retry?.cancel(); retry = nil
        connect()
    }

    func close() {
        userID = nil
        retry?.cancel(); retry = nil
        drop()
    }

    private func connect() {
        guard let userID, socket == nil else { return }
        let task = URLSession.shared.webSocketTask(with: client.liveURL)
        socket = task
        answered = true
        task.resume()
        Task { [weak self] in
            guard let self, let token = await self.client.currentSession?.accessToken, self.socket === task else { return }
            self.send(self.topic, "phx_join", ["access_token": token, "config": [
                "broadcast": ["self": false], "presence": ["key": ""],
                "postgres_changes": [["event": "*", "schema": "public", "table": "records",
                                      "filter": "user_id=eq.\(userID.lowercased())"]]] as [String: Any]])
            self.startBeat(token: token, on: task)
            await self.listen(on: task)
        }
    }

    private func listen(on task: URLSessionWebSocketTask) async {
        while socket === task {
            guard let message = try? await task.receive() else {
                if socket === task { drop() }
                return
            }
            guard socket === task, case .string(let text) = message,
                  let d = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { continue }
            if d["topic"] as? String == "phoenix" { answered = true; continue }
            guard d["topic"] as? String == topic else { continue }
            let event = d["event"] as? String, status = (d["payload"] as? [String: Any])?["status"] as? String
            if event == "postgres_changes" { onChange() }
            else if event == "system", status == "ok" {
                // Listening from now on. Fetch once more for anything written just before.
                tries = 0
                say(true)
                onChange()
            } else if event == "phx_error" || event == "phx_close" || status == "error" { drop() }
        }
    }

    private func startBeat(token first: String, on task: URLSessionWebSocketTask) {
        beat?.cancel()
        beat = Task { [weak self] in
            var token = first
            while true {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled, let self, self.socket === task else { return }
                guard self.answered else { self.drop(); return }
                self.answered = false
                self.send("phoenix", "heartbeat", [:])
                if let now = await self.client.currentSession?.accessToken, now != token {
                    token = now
                    self.send(self.topic, "access_token", ["access_token": now])
                }
            }
        }
    }

    private func send(_ topic: String, _ event: String, _ payload: [String: Any]) {
        ref += 1
        guard let socket, let data = try? JSONSerialization.data(withJSONObject:
            ["topic": topic, "event": event, "payload": payload, "ref": String(ref)] as [String: Any]) else { return }
        socket.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    private func say(_ up: Bool) {
        guard up != isUp else { return }
        isUp = up
        onState(up)
    }

    private func drop() {
        let was = isUp
        beat?.cancel(); beat = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        say(false)
        guard userID != nil else { return }
        // The usual reason is an expired login; an ordinary sync renews it.
        if was { onChange() }
        guard retry == nil else { return }
        let wait = min(60, pow(2, Double(tries)))
        tries += 1
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.retry = nil
            self.connect()
        }
    }
}
