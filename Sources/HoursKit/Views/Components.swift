import SwiftUI
import AppKit

// MARK: - Numbers

extension View {
    /// Every figure in this app is monospaced with tabular digits so columns
    /// line up and a ticking clock does not shuffle the layout.
    func figure(_ size: CGFloat, weight: Font.Weight = .regular) -> some View {
        self.font(.system(size: size, weight: weight, design: .monospaced))
            .monospacedDigit()
    }
}

// MARK: - Time field

/// A time-of-day field that can be empty. Empty shows a "Set" button rather
/// than a misleading midnight.
/// The system's own date and time field, without its black box.
struct DateField: View {
    @Binding var date: Date
    var parts: NSDatePicker.ElementFlags = .hourMinute
    var body: some View {
        Raw(date: $date, parts: parts)
            .frame(height: 18)
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .background(Ink.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private struct Raw: NSViewRepresentable {
        @Binding var date: Date
        let parts: NSDatePicker.ElementFlags

        func makeNSView(context: Context) -> NSDatePicker {
            let p = NSDatePicker()
            p.datePickerStyle = .textField
            p.datePickerElements = parts
            p.isBordered = false
            p.isBezeled = false
            p.drawsBackground = false
            p.focusRingType = .none
            p.alignment = .center
            p.textColor = .white
            p.font = NSFont(name: "AvenirNext-DemiBold", size: 12) ?? .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            p.dateValue = date
            p.target = context.coordinator
            p.action = #selector(Coordinator.changed(_:))
            return p
        }
        func updateNSView(_ p: NSDatePicker, context: Context) {
            context.coordinator.parent = self
            // Setting it while someone is typing would throw them out of the part they are on.
            if p.dateValue != date { p.dateValue = date }
        }
        func makeCoordinator() -> Coordinator { Coordinator(self) }

        final class Coordinator: NSObject {
            var parent: Raw
            init(_ parent: Raw) { self.parent = parent }
            @MainActor @objc func changed(_ sender: NSDatePicker) { parent.date = sender.dateValue }
        }
    }
}

struct OptionalTimeField: View {
    @Binding var value: Date?
    /// The day the time belongs to, so a new value lands on the right date.
    let day: Date
    let defaultHour: Int

    var body: some View {
        HStack(spacing: 3) {
            if value != nil {
                DateField(date: Binding(get: { value ?? day }, set: { value = $0 }))
                    .frame(width: 62)

                Button {
                    value = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Ink.faint)
                }
                .buttonStyle(.plain)
                .help("Clear")
            } else {
                Button("Set") {
                    value = Calendar.current.date(
                        bySettingHour: defaultHour, minute: 0, second: 0, of: day
                    ) ?? day
                }
                .buttonStyle(.plain)
                .type(12)
                .foregroundStyle(Ink.faint)
                .frame(width: 62, height: 24)
                .background(Ink.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }
}

// MARK: - Chrome

/// The name of a group of settings.
struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text).type(16, .semibold).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
    }
}

struct Divider1: View {
    var body: some View { Rectangle().fill(Ink.hair).frame(height: 1) }
}

/// The big figure at the top right of a page, and what it is made of.
struct Headline: View {
    let value: String
    let note: String
    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(value).num(32, .semibold).tracking(-0.7).lineLimit(1).minimumScaleFactor(0.6)
            Text(note).num(13).foregroundStyle(Ink.soft).lineLimit(1)
        }
    }
}
