import SwiftUI
import AppKit
import ServiceManagement

struct SettingsPane: View {
    @EnvironmentObject var c: StoreController

    @EnvironmentObject var account: CloudAccount
    @State private var rateText = ""
    @State private var newPassword = ""
    @State private var pwMessage = ""
    @State private var loginError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    JobTabs()
                    Spacer()
                    Text(c.jobs.count > 1
                         ? "Pay and billing are for \(c.job.name). Your name and account are shared."
                         : "Pay, billing, and what goes on the timesheet.")
                        .type(13).foregroundStyle(Ink.soft)
                }
                group { jobsSection }
                group { paySection }
                group { cycleSection }
                group { extrasSection }
                group { accountSection }
                group { menuBarSection }
                group { deliverySection }
            }
            .frame(maxWidth: 760)
            .padding(.horizontal, 24).padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
    }

    private func group<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        content().frame(maxWidth: .infinity, alignment: .leading).padding(20).card(16)
    }

    // MARK: Jobs

    /// Who you work for. Everything in the three sections below this one
    /// belongs to whichever job is selected; everything below those belongs to
    /// you and is shared across all of them.
    private var jobsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionLabel(text: "Who you work for")
                Spacer()
                Button {
                    c.addJob(name: "New job")
                } label: {
                    Label("Add employer", systemImage: "plus")
                }
                .buttonStyle(PillButton(kind: .line, height: 28))
            }

            Text("Each one keeps its own rate, fortnight and extras, and gets its own timesheet. A single day can hold hours for more than one of them.")
                .type(13)
                .foregroundStyle(Ink.soft)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(c.allJobs) { job in
                JobRow(job: job, selected: job.id == c.selectedJobID)
            }

        }
    }

    // MARK: Pay

    private var paySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: c.jobs.count > 1 ? "Pay for \(c.job.name)" : "Pay")

            PillPicker(options: PayType.allCases.map { ($0, $0.label) }, selection: Binding(
                get: { c.job.payType },
                set: { v in c.updateSelectedJob { $0.payType = v } }
            ), height: 28)

            HStack(spacing: 8) {
                TextField("0.00", text: $rateText)
                    .textFieldStyle(WellField())
                    .num(14)
                    .frame(width: 110)
                    .onChange(of: rateText) { _, new in
                        guard let v = Fmt.parseDecimal(new), v != c.job.rate else { return }
                        c.updateSelectedJob { $0.rate = v }
                    }

                TextField("CAD", text: Binding(
                    get: { c.job.currencyCode },
                    set: { v in
                        let code = v.uppercased().trimmingCharacters(in: .whitespaces)
                        c.updateSelectedJob { $0.currencyCode = String(code.prefix(3)) }
                    }
                ))
                .textFieldStyle(WellField())
                .num(14)
                .frame(width: 64)

                Text(c.job.payType.ratePerLabel)
                    .type(13)
                    .foregroundStyle(Ink.soft)
            }

            Text(payExplanation)
                .type(13)
                .foregroundStyle(Ink.soft)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { rateText = Fmt.plain(c.job.rate) }
    }

    private var payExplanation: String {
        switch c.job.payType {
        case .hourly:
            return "Pay is the rate times the hours worked each day."
        case .daily:
            return "Pay is the rate once for every day with any worked time. Hours are still recorded on the timesheet."
        case .monthly:
            return "Each worked day counts as one day's share of its own month, so a full two weeks of a 30-day month pays 14/30 of the rate."
        }
    }

    // MARK: Cycle

    private var cycleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: c.jobs.count > 1 ? "Billing for \(c.job.name)" : "Billing")

            PillPicker(options: PayCycle.allCases.map { ($0, $0.label) }, selection: Binding(
                get: { c.job.cycle },
                set: { v in c.updateSelectedJob { $0.cycle = v } }
            ), height: 28)

            Text(c.job.cycle.explanation)
                .type(13)
                .foregroundStyle(Ink.soft)
                .fixedSize(horizontal: false, vertical: true)

            if c.job.cycle == .fortnight {
                HStack(spacing: 10) {
                    DateField(date: Binding(
                        get: { c.job.periodAnchor },
                        set: { v in c.updateSelectedJob { $0.periodAnchor = Calendar.current.startOfDay(for: v) } }
                    ), parts: .yearMonthDay)
                    .frame(width: 112)

                    Text("the first day of any one of your periods")
                        .type(13)
                        .foregroundStyle(Ink.soft)
                }

                Text("Periods run \(PayPeriod.length) days and roll forward and back from this date. Right now that puts you in \(Fmt.periodRangeLong(c.currentPeriod)).")
                    .type(13)
                    .foregroundStyle(Ink.soft)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                // The anchor still exists on the job, untouched — switching
                // back to fortnights restores the cycle it had rather than
                // starting a new one from today.
                Text(contractSummary)
                    .type(13)
                    .foregroundStyle(Ink.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var contractSummary: String {
        let span = c.contractSpan(for: c.job)
        let s = c.summary(for: span, job: c.job)
        guard s.daysWorked > 0 else {
            return "Nothing clocked for this job yet. The first day you record becomes the start of the contract."
        }
        return "Running since \(Fmt.monthDayYear.string(from: span.start)) — "
            + "\(s.daysWorked) day\(s.daysWorked == 1 ? "" : "s"), "
            + "\(Fmt.units(s.workedHours)) hours, "
            + "\(Fmt.money(s.total, code: c.job.currencyCode)) in total."
    }

    // MARK: Extras

    private var extrasSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionLabel(text: c.jobs.count > 1 ? "Daily extras for \(c.job.name)" : "Daily extras")
                Spacer()
                Button {
                    c.updateSelectedJob { $0.extras.append(ExtraDefinition(name: "New extra", defaultAmount: 0)) }
                } label: {
                    Label("Add extra", systemImage: "plus")
                }
                .buttonStyle(PillButton(kind: .line, height: 28))
            }

            Text("Anything you charge per day — transit, parking, mileage. Tick it on the days it applies to, and change the amount on any day that differs.")
                .type(13)
                .foregroundStyle(Ink.soft)
                .fixedSize(horizontal: false, vertical: true)

            if c.job.extras.isEmpty {
                Text("No extras yet.")
                    .type(13)
                    .foregroundStyle(Ink.faint)
            }

            ForEach(c.job.extras) { def in
                ExtraDefinitionRow(definition: def, currencyCode: c.job.currencyCode)
            }

            Text("The amount is copied onto a day when you tick it, so changing it here never rewrites a period you already sent.")
                .type(13)
                .foregroundStyle(Ink.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Account

    @ViewBuilder
    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Account")

            switch account.state {
            case .signedOut:
                Text("Sign in to sync your hours with the website and your phone. Everything keeps working offline either way.")
                    .type(13).foregroundStyle(Ink.soft)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Sign in") { account.door = .signIn }
                        .buttonStyle(.solid)
                    Button("Create account") { account.door = .create }.buttonStyle(.line)
                }

            case .needsInvite(let email):
                Text("Signed in as \(email). Enter the invite code from your manager to unlock syncing.")
                    .type(13).foregroundStyle(Ink.soft)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Enter code") { account.door = .signIn }
                        .buttonStyle(.solid)
                    Button("Sign out") { account.signOut() }.buttonStyle(PillButton(kind: .ghost, height: 28))
                }

            case .ready(let email):
                HStack(spacing: 8) {
                    Circle().fill(account.lastError == nil ? Ink.mint : Ink.amber)
                        .frame(width: 8, height: 8)
                    Text(email).num(13)
                    Text(account.status).type(13).foregroundStyle(Ink.soft)
                    Spacer()
                    Button("Sync now") { Task { await account.syncNow() } }
                        .buttonStyle(PillButton(kind: .line, height: 28))
                        .disabled(account.busy)
                    Button("Sign out") { account.signOut() }.buttonStyle(PillButton(kind: .ghost, height: 28))
                }
                HStack(spacing: 8) {
                    SecureField("New password", text: $newPassword)
                        .textFieldStyle(WellField()).frame(width: 180)
                    Button("Change password") {
                        Task {
                            pwMessage = await account.changePassword(to: newPassword) ?? "Password changed."
                            if pwMessage == "Password changed." { newPassword = "" }
                        }
                    }
                    .buttonStyle(PillButton(kind: .line, height: 28))
                    .disabled(account.busy || newPassword.isEmpty)
                }
                if !pwMessage.isEmpty {
                    Text(pwMessage).type(13)
                        .foregroundStyle(pwMessage == "Password changed." ? Ink.mint : Ink.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if account.signedInWithWeakPassword {
                    Text("Your password is your invite code. Everyone given that code could sign in as you — change it above.")
                        .type(13).foregroundStyle(Ink.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let at = account.lastSyncedAt {
                    Text("Last synced \(Fmt.clockTime.string(from: at)). Changes go up as you make them.")
                        .type(12).foregroundStyle(Ink.faint)
                }
            }

            if let err = account.lastError {
                Text(err).type(13).foregroundStyle(Ink.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Menu bar

    private var menuBarSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Menu bar")

            Picker("", selection: Binding(
                get: { c.settings.menuBarStat },
                set: { v in c.updateSettings { $0.menuBarStat = v } }
            )) {
                ForEach(MenuBarStat.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: 260)

            HStack(spacing: 8) {
                Text(c.settings.menuBarStat.explanation)
                    .type(13)
                    .foregroundStyle(Ink.soft)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            }

            HStack(spacing: 6) {
                Text("Showing now")
                    .type(12)
                    .foregroundStyle(Ink.faint)
                Image(systemName: c.isClockedIn ? (c.isPaused ? "pause.circle" : "record.circle") : "clock")
                    .type(13)
                Text(c.menuBarText() ?? "—")
                    .num(13, .medium)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Ink.field, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: Delivery

    private var deliverySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Timesheet and delivery")

            LabeledField(label: "Your name", text: Binding(
                get: { c.settings.yourName },
                set: { v in c.updateSettings { $0.yourName = v } }
            ), placeholder: "printed on the timesheet")

            LabeledField(label: "Boss's email", text: Binding(
                get: { c.job.bossEmail },
                set: { v in c.updateSelectedJob { $0.bossEmail = v } }
            ), placeholder: "used to pre-fill the draft — nothing is ever sent automatically")

            Toggle(isOn: Binding(
                get: { c.settings.launchAtLogin },
                set: { setLaunchAtLogin($0) }
            )) {
                Text("Open Hours at login").type(13)
            }
            .toggleStyle(.checkbox)

            if let loginError {
                Text(loginError)
                    .type(13)
                    .foregroundStyle(Ink.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                Text("Data file")
                    .type(13)
                    .foregroundStyle(Ink.soft)
                Text(c.storeLocation.path)
                    .type(12)
                    .foregroundStyle(Ink.faint)
                    .textSelection(.enabled)
                Button("Show") {
                    NSWorkspace.shared.activateFileViewerSelecting([c.storeLocation])
                }
                .buttonStyle(PillButton(kind: .ghost, height: 28))
                .type(12)
            }
            .padding(.top, 4)
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            loginError = nil
            c.updateSettings { $0.launchAtLogin = on }
        } catch {
            loginError = "Could not change the login item: \(error.localizedDescription)"
        }
    }
}

// MARK: - Rows

private struct ExtraDefinitionRow: View {
    @EnvironmentObject var c: StoreController
    let definition: ExtraDefinition
    let currencyCode: String

    @State private var amountText = ""

    var body: some View {
        HStack(spacing: 8) {
            TextField("name", text: Binding(
                get: { definition.name },
                set: { v in update { $0.name = v } }
            ))
            .textFieldStyle(WellField())
            .type(13)
            .frame(width: 150)

            TextField("0.00", text: $amountText)
                .textFieldStyle(WellField())
                .num(13)
                .frame(width: 80)
                .onChange(of: amountText) { _, new in
                    guard let v = Fmt.parseDecimal(new), v != definition.defaultAmount else { return }
                    update { $0.defaultAmount = v }
                }

            Text(currencyCode)
                .num(12)
                .foregroundStyle(Ink.faint)

            Toggle(isOn: Binding(
                get: { definition.onByDefault },
                set: { v in update { $0.onByDefault = v } }
            )) {
                Text("tick on new days by default").type(13)
            }
            .toggleStyle(.checkbox)

            Spacer()

            Button {
                c.updateSelectedJob { $0.extras.removeAll { $0.id == definition.id } }
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Remove this extra. Days that already use it keep their amount.")
        }
        .onAppear { amountText = Fmt.plain(definition.defaultAmount) }
    }

    private func update(_ block: @escaping (inout ExtraDefinition) -> Void) {
        c.updateSelectedJob { j in
            guard let i = j.extras.firstIndex(where: { $0.id == definition.id }) else { return }
            block(&j.extras[i])
        }
    }
}

private struct LabeledField: View {
    let label: String
    @Binding var text: String
    let placeholder: String

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .type(13)
                .frame(width: 100, alignment: .leading)
            TextField(placeholder, text: $text)
                .textFieldStyle(WellField())
                .type(13)
                .frame(maxWidth: 380)
        }
    }
}

/// One employer in the settings list: what they pay, and the two ways to stop
/// using them.
private struct JobRow: View {
    @EnvironmentObject var c: StoreController
    let job: Job
    let selected: Bool

    @State private var name: String = ""
    @State private var confirmingDelete = false

    var body: some View {
        HStack(spacing: 9) {
            Circle()
                .fill(JobPalette.color(job.colorIndex))
                .frame(width: 9, height: 9)
                .onTapGesture { c.updateJob(job.id) { $0.colorIndex += 1 } }
                .help("Change this job's colour")

            TextField("Employer", text: $name)
                .textFieldStyle(WellField())
                .type(13)
                .frame(width: 170)
                .onChange(of: name) { _, new in
                    let trimmed = new.trimmingCharacters(in: .whitespaces)
                    guard !trimmed.isEmpty, trimmed != job.name else { return }
                    c.updateJob(job.id) { $0.name = trimmed }
                }

            Text("\(Fmt.plain(job.rate)) \(job.currencyCode) \(job.payType.ratePerLabel)")
                .num(12)
                .foregroundStyle(Ink.soft)

            if job.archived {
                Text("Archived")
                    .type(12, .semibold)
                    .foregroundStyle(Ink.faint)
            }

            Spacer()

            if !selected && !job.archived {
                Button("Open") { c.select(jobID: job.id) }
                    .buttonStyle(PillButton(kind: .line, height: 28))
            }

            if job.archived {
                Button("Restore") { c.setArchived(job.id, false) }
                    .buttonStyle(PillButton(kind: .line, height: 28))
            } else if c.canDelete(job.id) {
                // Nothing to lose, so offer the clean removal.
                Button(role: .destructive) {
                    c.deleteJob(job.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete this job. It has no hours on it.")
            } else if c.jobs.count > 1 {
                // It has hours, so hide it rather than destroy them. A local
                // delete of days the server knows about would simply be pushed
                // back on the next sync anyway.
                Button {
                    c.setArchived(job.id, true)
                } label: {
                    Image(systemName: "archivebox")
                }
                .buttonStyle(.borderless)
                .help("Archive this job. Its hours are kept and its tab is hidden.")
            }
        }
        .padding(.vertical, 2)
        .onAppear { name = job.name }
        .onChange(of: job.name) { _, new in if new != name { name = new } }
    }
}
