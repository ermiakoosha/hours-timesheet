import SwiftUI

/// The tints jobs wear in the tab strip. Indexed with a wrap, so there is no
/// limit on how many employers you can add.
enum JobPalette {
    static let colors: [Color] = [
        Color(red: 0.11, green: 0.66, blue: 0.91),   // blue
        Color(red: 0.95, green: 0.71, blue: 0.26),   // amber
        Color(red: 0.25, green: 0.72, blue: 0.56),   // green
        Color(red: 0.78, green: 0.38, blue: 0.72),   // violet
        Color(red: 0.91, green: 0.45, blue: 0.33),   // coral
        Color(red: 0.42, green: 0.52, blue: 0.86),   // indigo
    ]

    static func color(_ index: Int) -> Color {
        colors[((index % colors.count) + colors.count) % colors.count]
    }
}

/// One tab per employer, across the top of every pane. Switching re-scopes the
/// whole window: the fortnight, the history and the pay settings all belong to
/// whichever job is selected.
struct JobTabs: View {
    @EnvironmentObject var c: StoreController
    @State private var renaming: UUID?
    @State private var draftName: String = ""
    @FocusState private var renameFocused: Bool

    var body: some View {
        // A plain row rather than a horizontal ScrollView: with a handful of
        // employers there is nothing to scroll, and a ScrollView here reports
        // no width at all when the strip is drawn offscreen.
        HStack(spacing: 6) {
            ForEach(c.jobs) { job in tab(job) }
            Button {
                beginRename(c.addJob(name: "New job"))
            } label: { Image(systemName: "plus").font(.system(size: 12, weight: .bold)) }
                .buttonStyle(RoundButton(size: 32))
                .help("Add another employer, with its own rate and fortnight")
                .accessibilityLabel("Add another employer")
        }
    }

    @ViewBuilder
    private func tab(_ job: Job) -> some View {
        let selected = job.id == c.selectedJobID
        let tint = JobPalette.color(job.colorIndex)
        let clockHere = c.clock(for: job.id) != nil

        Group {
            if renaming == job.id {
                TextField("", text: $draftName)
                    .textFieldStyle(.plain)
                    .type(13, .semibold)
                    .foregroundStyle(Ink.navy)
                    .frame(width: 112)
                    .focused($renameFocused)
                    .onSubmit { commitRename(job) }
                    // Clicking away is a commit, not a cancel: losing a name
                    // you just typed because you reached for the mouse is the
                    // more annoying of the two.
                    .onChange(of: renameFocused) { _, focused in
                        if !focused { commitRename(job) }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 32)
            } else {
                HStack(spacing: 6) {
                    Circle().fill(tint).frame(width: 9, height: 9)
                    Text(job.name)
                        .type(13, .semibold)
                        .lineLimit(1)
                    if clockHere {
                        Image(systemName: "record.circle")
                            .font(.system(size: 9))
                            .foregroundStyle(selected ? Color(red: 0.78, green: 0.16, blue: 0.12) : Ink.coral)
                            .help("The clock is running for this job")
                    }
                }
                .foregroundStyle(selected ? Ink.navy : .white)
                .padding(.horizontal, 14)
                .frame(height: 32)
                // Hug the name rather than fill: a tab as wide as the strip
                // reads as a header, not as one of several.
                .frame(maxWidth: 170, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
                .contentShape(Capsule())
                .onTapGesture {
                    if selected { beginRename(job) } else { c.select(jobID: job.id) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .background(selected ? AnyShapeStyle(.white) : AnyShapeStyle(Ink.well), in: Capsule())
        .contextMenu {
            Button("Rename") { beginRename(job) }
            Button("Next colour") {
                c.updateJob(job.id) { $0.colorIndex += 1 }
            }
            Divider()
            if c.canDelete(job.id) {
                Button("Delete", role: .destructive) { c.deleteJob(job.id) }
            } else {
                Button("Archive") { c.setArchived(job.id, true) }
                    .disabled(c.jobs.count <= 1)
            }
        }
        .help(helpText(job))
    }

    private func helpText(_ job: Job) -> String {
        "\(Fmt.plain(job.rate)) \(job.currencyCode) \(job.payType.ratePerLabel)"
    }

    private func beginRename(_ job: Job) {
        c.select(jobID: job.id)
        draftName = job.name
        renaming = job.id
        DispatchQueue.main.async { renameFocused = true }
    }

    private func commitRename(_ job: Job) {
        guard renaming == job.id else { return }
        let trimmed = draftName.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { c.updateJob(job.id) { $0.name = trimmed } }
        renaming = nil
    }
}
