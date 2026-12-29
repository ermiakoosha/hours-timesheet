import Foundation
import AppKit

/// Puts the finished files where they can be sent. Nothing here sends anything
/// — the email path opens a draft for review and stops.
@MainActor
enum Delivery {

    struct Outcome {
        let message: String
    }

    static func deliver(result: ExportResult, settings: Settings, job: Job,
                        period: PayPeriod) -> Outcome {
        copyImageToClipboard(result.image)
        revealInFinder(result)

        let mailed = composeEmail(result: result, settings: settings, job: job, period: period)
        if mailed {
            return Outcome(message: "Image copied, folder open, and a draft is waiting in your mail app. Nothing has been sent.")
        }
        if job.bossEmail.trimmingCharacters(in: .whitespaces).isEmpty {
            return Outcome(message: "Image copied to clipboard and folder opened. Add your boss's email in Settings to get a draft too.")
        }
        return Outcome(message: "Image copied to clipboard and folder opened. No mail app answered, so attach the files yourself.")
    }

    // MARK: Pieces

    static func copyImageToClipboard(_ image: NSImage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
    }

    static func revealInFinder(_ result: ExportResult) {
        NSWorkspace.shared.activateFileViewerSelecting(result.allFiles)
    }

    /// Opens a pre-filled draft with both files attached. Returns false when no
    /// mail client can take it.
    @discardableResult
    static func composeEmail(result: ExportResult, settings: Settings, job: Job,
                             period: PayPeriod) -> Bool {
        let recipient = job.bossEmail.trimmingCharacters(in: .whitespaces)
        guard !recipient.isEmpty else { return false }
        guard let service = NSSharingService(named: .composeEmail) else { return false }

        service.recipients = [recipient]
        service.subject = subject(settings: settings, job: job, period: period)

        let items: [Any] = [body(result: result, settings: settings, job: job, period: period)]
            + result.allFiles as [Any]
        guard service.canPerform(withItems: items) else { return false }
        service.perform(withItems: items)
        return true
    }

    // MARK: Text

    nonisolated static func subject(settings: Settings, job: Job, period: PayPeriod) -> String {
        let who = settings.yourName.trimmingCharacters(in: .whitespaces)
        let range = Fmt.periodRangeLong(period)
        return who.isEmpty ? "Timesheet — \(range)" : "Timesheet — \(who) — \(range)"
    }

    static func body(result: ExportResult, settings: Settings, job: Job,
                     period: PayPeriod) -> String {
        let s = result.data.summary
        let code = job.currencyCode
        var lines: [String] = []

        lines.append("Hours for \(Fmt.periodRangeLong(period)).")
        lines.append("")
        lines.append("Days worked:   \(s.daysWorked)")
        lines.append("Hours worked:  \(Fmt.units(s.workedHours))")
        lines.append("Rate:          \(Fmt.plain(job.rate)) \(code) \(job.payType.ratePerLabel)")
        lines.append("Base pay:      \(Fmt.plain(s.basePay)) \(code)")
        for extra in s.extras {
            let label = "\(extra.name) × \(extra.count)"
            lines.append("\(label.padding(toLength: max(14, label.count), withPad: " ", startingAt: 0)) \(Fmt.plain(extra.amount)) \(code)")
        }
        lines.append("Total:         \(Fmt.plain(s.total)) \(code)")
        lines.append("")
        lines.append("Full breakdown is in the attached timesheet.")

        return lines.joined(separator: "\n")
    }
}
