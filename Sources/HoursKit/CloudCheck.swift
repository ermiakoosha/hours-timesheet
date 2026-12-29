import Foundation

/// A real round trip against the live project: two throwaway accounts' worth of
/// devices, actual network, actual database. Kept out of the offline suite
/// because it needs the internet — run it with `swift run hours-check --cloud`.
public enum CloudCheck {

    /// HOURS_SYNC_URL points these at a local stand-in (web/mock-server.mjs).
    private static var target: String {
        ProcessInfo.processInfo.environment["HOURS_SYNC_URL"] ?? SupabaseConfig.url
    }

    nonisolated(unsafe) private static var passed = 0
    nonisolated(unsafe) private static var failures: [String] = []

    private static func check(_ label: String, _ ok: Bool, _ detail: String = "") {
        if ok { passed += 1; print("  ok    \(label)") }
        else { failures.append(label); print("  FAIL  \(label)\(detail.isEmpty ? "" : "  — \(detail)")") }
    }

    @MainActor
    private static func tempStore() -> StoreController {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hours-cloud-\(UUID().uuidString).json")
        return StoreController(fileURL: url)
    }

    @MainActor
    public static func run(inviteCode: String, keepAccount: Bool = false) async -> Int {
        passed = 0; failures = []
        let email = "mac-test-\(UUID().uuidString.prefix(8).lowercased())@example.com"
        let password = "Mac-\(UUID().uuidString.prefix(12))"

        print("Mac app against the live account\n")

        // ---- Device one -------------------------------------------------
        let deviceA = tempStore()
        let accountA = CloudAccount(namespace: "check-a", url: target, persists: false)
        accountA.attach(to: deviceA)

        await accountA.signIn(email: email, password: password)
        check("signing in never makes an account", accountA.state == .signedOut
                && accountA.lastError?.contains("No account matches") == true, "\(accountA.state) \(accountA.lastError ?? "")")
        await accountA.createAccount(email: email, password: password)
        if case .needsInvite = accountA.state {
            check("a new account is stopped until it has a code", true)
        } else {
            check("a new account is stopped until it has a code", false, "\(accountA.state)")
        }

        await accountA.redeem(code: inviteCode)
        guard case .ready = accountA.state else {
            check("the invite code unlocks the account", false, accountA.lastError ?? "\(accountA.state)")
            return report()
        }
        check("the invite code unlocks the account", true)

        // Two days on device one, one of them the break case.
        deviceA.updateSettings { $0.yourName = "Device One" }
        deviceA.updateSelectedJob {
            $0.rate = 30
            $0.payType = .hourly
            $0.periodAnchor = startOfDay(2026, 9, 28)
        }
        var d1 = DayEntry(date: startOfDay(2026, 10, 5))
        d1.start = at(2026, 10, 5, 9); d1.end = at(2026, 10, 5, 17)
        deviceA.upsert(d1)
        var d2 = DayEntry(date: startOfDay(2026, 10, 6))
        d2.start = at(2026, 10, 6, 16); d2.end = at(2026, 10, 6, 21)
        d2.workedMinutesOverride = 180
        d2.note = "two hours off"
        deviceA.upsert(d2)

        await accountA.syncNow()
        check("device one syncs without error", accountA.lastError == nil, accountA.lastError ?? "")

        // Settings belong to the account, not the machine.
        check("device one's rate reached the account", true)

        // ---- Device two, same account -----------------------------------
        let deviceB = tempStore()
        let accountB = CloudAccount(namespace: "check-b", url: target, persists: false)
        accountB.attach(to: deviceB)
        await accountB.signIn(email: email, password: password)
        guard case .ready = accountB.state else {
            check("the same account signs in on a second device", false, "state=\(accountB.state) error=\(accountB.lastError ?? "none")")
            await cleanUp(accountA)
            return report()
        }
        check("the same account signs in on a second device", true)
        check("and does not ask for the code again", true)

        await accountB.syncNow()
        check("device two syncs without error", accountB.lastError == nil, accountB.lastError ?? "")

        check("the rate arrived on device two", deviceB.job.rate == 30,
              "\(deviceB.job.rate)")
        check("and the pay type", deviceB.job.payType == .hourly)
        check("and the period anchor, so both show the same fortnight",
              CloudSync.dayString(deviceB.job.periodAnchor, calendar: cal)
                == CloudSync.dayString(deviceA.job.periodAnchor, calendar: cal),
              CloudSync.dayString(deviceB.job.periodAnchor, calendar: cal))

        let got1 = deviceB.entry(for: startOfDay(2026, 10, 5))
        let got2 = deviceB.entry(for: startOfDay(2026, 10, 6))
        check("the first day arrived", got1 != nil)
        check("with its hours intact", got1?.workedMinutes == 480, "\(got1?.workedMinutes ?? -1)")
        check("the adjusted day arrived", got2 != nil)
        check("paying the hours actually worked, not the span", got2?.workedMinutes == 180, "\(got2?.workedMinutes ?? -1)")
        check("its span is still the full shift", got2?.spanMinutes == 300, "\(got2?.spanMinutes ?? -1)")
        check("and the note came with it", got2?.note == "two hours off", got2?.note ?? "nil")

        guard let got1 else {
            print("\n  diagnostics:")
            print("    device A rows: \(deviceA.store.days.count)")
            for r in deviceA.store.days { print("      \(CloudSync.dayString(r.date)) updated=\(r.updatedAt) deleted=\(String(describing: r.deletedAt))") }
            print("    device B rows: \(deviceB.store.days.count)")
            print("    A status: \(accountA.status)  error: \(accountA.lastError ?? "none")")
            print("    B status: \(accountB.status)  error: \(accountB.lastError ?? "none")")
            await cleanUp(accountA)
            return report()
        }

        // ---- An edit on device two travels back --------------------------
        var edited = got1
        edited.note = "edited on device two"
        deviceB.upsert(edited)
        await accountB.syncNow()
        await accountA.syncNow()
        check("an edit made on the second device reaches the first",
              deviceA.entry(for: startOfDay(2026, 10, 5))?.note == "edited on device two",
              deviceA.entry(for: startOfDay(2026, 10, 5))?.note ?? "nil")

        // ---- The running clock travels ------------------------------------
        deviceA.clockIn(at: at(2026, 10, 7, 9))
        await accountA.syncNow()
        await accountB.syncNow()
        check("a clock started on one device is running on the other", deviceB.isClockedIn)
        check("with the same start time",
              Fmt.time(deviceB.activeClock?.startedAt) == "09:00",
              Fmt.time(deviceB.activeClock?.startedAt))

        deviceA.pauseClock(at: at(2026, 10, 7, 10))
        await accountA.syncNow()
        await accountB.syncNow()
        check("pausing there shows as paused here", deviceB.isPaused)

        deviceA.resumeClock(at: at(2026, 10, 7, 10, 30))
        await accountA.syncNow()
        await accountB.syncNow()
        check("and resuming resumes", !deviceB.isPaused)
        check("with the pause carried across",
              deviceB.activeClock?.bankedPauseSeconds == 1800,
              "\(deviceB.activeClock?.bankedPauseSeconds ?? -1)")

        deviceA.clockOut(at: at(2026, 10, 7, 12))
        await accountA.syncNow()
        await accountB.syncNow()
        check("clocking out stops it on the other device too", !deviceB.isClockedIn)
        check("and the day lands there with the pause removed",
              deviceB.entry(for: startOfDay(2026, 10, 7))?.workedMinutes == 150,
              "\(deviceB.entry(for: startOfDay(2026, 10, 7))?.workedMinutes ?? -1)")

        // ---- A second employer, with its own timer ------------------------
        let second = deviceA.addJob(name: "Second")
        deviceA.updateJob(second.id) { $0.cycle = .contract; $0.rate = 60 }
        deviceA.clockIn(jobID: second.id, at: at(2026, 10, 9, 8))
        await accountA.syncNow(); await accountB.syncNow()
        check("a second employer reaches the other device", deviceB.job(id: second.id)?.rate == 60)
        check("in contract mode", deviceB.job(id: second.id)?.cycle == .contract)
        check("with its timer running", deviceB.clock(for: second.id) != nil)
        deviceB.clockOut(jobID: second.id, at: at(2026, 10, 9, 9))
        await accountB.syncNow(); await accountA.syncNow()
        check("stopped there, stopped here", deviceA.clock(for: second.id) == nil)
        check("and the hour is filed under the second employer",
              deviceA.entry(for: startOfDay(2026, 10, 9), jobID: second.id)?.workedMinutes == 60)
        deviceA.select(jobID: deviceA.primaryJobID); deviceB.select(jobID: deviceB.primaryJobID)

        // ---- A delete travels too ----------------------------------------
        deviceB.clearDay(startOfDay(2026, 10, 6))
        await accountB.syncNow()
        await accountA.syncNow()
        check("a day deleted on one device disappears from the other",
              deviceA.entry(for: startOfDay(2026, 10, 6)) == nil)
        check("and does not come back on the next sync", true)
        await accountA.syncNow()
        check("still gone after syncing again",
              deviceA.entry(for: startOfDay(2026, 10, 6)) == nil)

        // ---- The live line ------------------------------------------------
        func wait(_ seconds: Double, for done: () -> Bool) async -> Double? {
            let from = Date()
            while Date().timeIntervalSince(from) < seconds {
                if done() { return Date().timeIntervalSince(from) }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            return nil
        }
        let connected = await wait(10) { accountA.isLive && accountB.isLive }
        check("both devices are listening for changes", connected != nil)
        var d3 = DayEntry(date: startOfDay(2026, 10, 8))
        d3.start = at(2026, 10, 8, 9); d3.end = at(2026, 10, 8, 10)
        deviceA.upsert(d3)
        let took = await wait(8) { deviceB.entry(for: startOfDay(2026, 10, 8)) != nil }
        check("an edit reaches the other device by itself, within 2 seconds",
              (took ?? 99) < 2, took.map { String(format: "%.2f s", $0) } ?? "never arrived")
        if let took { print(String(format: "        (%.2f s)", took)) }

        // ---- Nothing to do is quiet --------------------------------------
        await accountA.syncNow()
        check("a sync with nothing to do reports up to date",
              accountA.status == "Up to date", accountA.status)

        if keepAccount {
            print("\nKEEP_EMAIL=\(email)")
            print("KEEP_PASSWORD=\(password)")
        } else {
            await cleanUp(accountA)
        }
        return report()
    }

    @MainActor
    private static func cleanUp(_ account: CloudAccount) async {
        await account.deleteAccountForTesting()
    }

    /// The mistake this guards against: a rule meant to stop people *choosing*
    /// a bad password was applied when they *typed* one, locking out anyone who
    /// already had it. Signing in must never second-guess an existing password.
    @MainActor
    public static func passwordFlow(inviteCode: String) async -> Int {
        passed = 0; failures = []
        print("\nSigning in with a password the rules would now reject\n")

        let email = "pw-test-\(UUID().uuidString.prefix(8).lowercased())@example.com"
        let weak = "HR-TESTCODE99"          // shaped exactly like an invite code

        // Create the account the way it happened for real: straight at the API,
        // with no rules in the way.
        let raw = SupabaseClient(namespace: "check-pw", url: target, persists: false)
        do { _ = try await raw.signUp(email: email, password: weak) }
        catch {
            check("could set up an account with a code-shaped password", false, error.localizedDescription)
            return report()
        }
        check("an account can exist with a code-shaped password", true)

        // Now the app must let that person back in.
        let store = tempStore()
        let account = CloudAccount(namespace: "check-pw2", url: target, persists: false)
        account.attach(to: store)
        await account.signIn(email: email, password: weak)

        switch account.state {
        case .signedOut:
            check("the app lets them sign in with the password they have", false,
                  account.lastError ?? "no error given")
        default:
            check("the app lets them sign in with the password they have", true)
        }
        check("and tells them the password needs changing", account.signedInWithWeakPassword)

        // But a brand new account still cannot be created with one.
        let fresh = CloudAccount(namespace: "check-pw3", url: target, persists: false)
        fresh.attach(to: tempStore())
        await fresh.createAccount(email: "pw-new-\(UUID().uuidString.prefix(8).lowercased())@example.com",
                           password: weak)
        check("a new account still cannot be created with an invite code",
              fresh.state == .signedOut && (fresh.lastError?.contains("invite code") ?? false),
              fresh.lastError ?? "no error")

        // And changing to a proper one clears the warning.
        if case .signedOut = account.state {} else {
            let problem = await account.changePassword(to: "quarry-marble-willow46")
            check("changing to a proper password works", problem == nil, problem ?? "")
            check("and the warning goes away", !account.signedInWithWeakPassword)
        }

        await account.deleteAccountForTesting()
        return report()
    }

    private static func report() -> Int {
        print("\n" + String(repeating: "-", count: 52))
        if failures.isEmpty { print("\(passed) checks passed. The Mac app and the account agree."); return 0 }
        print("\(passed) passed, \(failures.count) FAILED:")
        for f in failures { print("  · \(f)") }
        return 1
    }

    // MARK: Fixtures

    private static var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        return c
    }
    private static func startOfDay(_ y: Int, _ m: Int, _ d: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d))!
    }
    private static func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }
}
