import SwiftUI

/// The way in. Signing in and creating an account are separate on purpose:
/// they used to be one button, and a mistyped email quietly made a new,
/// empty account.
struct AccountSheet: View {
    @EnvironmentObject var account: CloudAccount
    @Environment(\.dismiss) private var dismiss
    @State var door: CloudAccount.Door
    @State private var email = ""
    @State private var password = ""
    @State private var again = ""
    @State private var code = ""

    private var invited: String? {
        if case .needsInvite(let email) = account.state { return email }
        return nil
    }
    private var cleanEmail: String { email.trimmingCharacters(in: .whitespaces) }
    private var mismatch: Bool { door == .create && !again.isEmpty && again != password }
    private var canGo: Bool {
        if account.busy { return false }
        if invited != nil { return !code.isEmpty }
        return !cleanEmail.isEmpty && !password.isEmpty && (door == .signIn || again == password)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let invited {
                heading("Enter your invite code", "You're signed in as \(invited). The code turns syncing on.")
                field("Invite code") { TextField("", text: $code) }
            } else {
                PillPicker(options: [(CloudAccount.Door.signIn, "Sign in"), (.create, "Create account")], selection: $door)

                if door == .signIn {
                    heading("Sign in to your account", "Use the same email and password as on the website.")
                } else {
                    heading("Create a new account", "For someone who doesn't have one yet. You'll need an invite code next.")
                }
                field("Email") { TextField("", text: $email).textContentType(.username) }
                field("Password") { SecureField("", text: $password) }
                if door == .create {
                    field("Password again") { SecureField("", text: $again) }
                }
            }

            if let problem = mismatch ? "The two passwords don't match." : account.lastError {
                Text(problem).type(13, .semibold).foregroundStyle(Ink.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if invited != nil {
                    Button("Use another account") { account.signOut(); door = .signIn }.buttonStyle(PillButton(kind: .ghost, height: 32))
                }
                Spacer()
                if account.busy { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.buttonStyle(.ghost).keyboardShortcut(.cancelAction)
                Button(invited != nil ? "Continue" : door == .signIn ? "Sign in" : "Create account", action: go)
                    .buttonStyle(.solid)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canGo)
            }
        }
        .padding(28)
        .frame(width: 420)
        .foregroundStyle(.white)
        .background(Ink.sheet)
        .environment(\.colorScheme, .dark)
        .onChange(of: door) { account.clearError(); password = ""; again = "" }
        .onChange(of: account.state) {
            password = ""; again = ""
            if case .ready = account.state { dismiss() }
        }
    }

    private func heading(_ title: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).type(21, .semibold)
            Text(note).type(13).foregroundStyle(Ink.soft)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func field(_ label: String, @ViewBuilder _ input: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).type(13, .semibold)
            input().textFieldStyle(WellField()).type(15).accessibilityLabel(label)
        }
    }

    private func go() {
        Task {
            if invited != nil { await account.redeem(code: code) }
            else if door == .signIn { await account.signIn(email: cleanEmail, password: password) }
            else { await account.createAccount(email: cleanEmail, password: password) }
        }
    }
}
