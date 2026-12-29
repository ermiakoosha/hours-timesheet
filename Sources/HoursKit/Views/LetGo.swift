import AppKit

/// Lets go of a text box the way people expect: press Return, or click
/// anywhere else. A Mac text box does neither by itself. It keeps the cursor
/// after Return, and a click on empty space or on a button leaves the cursor
/// where it was. The box then looked stuck, and what was typed in it could
/// still be written much later.
///
/// Leaving is what saves, so this only ever has to move the cursor out.
@MainActor
public enum LetGo {
    private static var monitor: Any?

    public static func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
            MainActor.assumeIsolated { watch(event) }
            return event
        }
    }

    private static func watch(_ event: NSEvent) {
        guard let window = event.window ?? NSApp.keyWindow, let box = box(in: window) else { return }
        if event.type == .keyDown {
            // Return in a sheet presses its main button, so leave sheets alone.
            guard event.keyCode == 36 || event.keyCode == 76, window.sheetParent == nil else { return }
            // Half-composed text, as in Japanese, uses Return to accept a word.
            if let text = window.firstResponder as? NSTextView, text.hasMarkedText() { return }
            DispatchQueue.main.async {
                if self.box(in: window) === box { window.makeFirstResponder(nil) }
            }
        } else {
            // The drawn box is a little larger than the text inside it.
            let spot = box.convert(event.locationInWindow, from: nil)
            if !box.bounds.insetBy(dx: -8, dy: -5).contains(spot) { window.makeFirstResponder(nil) }
        }
    }

    /// The text or date box holding the cursor, if one does.
    static func box(in window: NSWindow) -> NSView? {
        if let text = window.firstResponder as? NSTextView, text.isFieldEditor { return text.delegate as? NSView ?? text }
        return window.firstResponder as? NSDatePicker
    }
}
