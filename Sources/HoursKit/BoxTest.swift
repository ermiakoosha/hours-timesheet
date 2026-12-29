import AppKit

/// Types and clicks in the real window, on a scratch file only, to prove that a
/// box saves and lets go. `Hours --store FILE --boxes [--page period]`
@MainActor
public enum BoxTest {
    public static func run(_ w: NSWindow, _ c: StoreController, page: String) async -> [String] {
        var said: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { said.append("\(ok ? "ok  " : "FAIL") \(name)\(detail.isEmpty ? "" : " (\(detail))")") }
        func wait(_ s: Double = 0.35) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func click(_ p: NSPoint) async {
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            }
            await wait()
        }
        func key(_ s: String, _ code: UInt16) async {
            for t in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                            context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
            }
            await wait(0.06)
        }
        func type(_ s: String) async {
            (w.firstResponder as? NSTextView)?.selectAll(nil)
            for ch in s { await key(String(ch), 0) }
            await wait()
        }
        func fields() -> [NSTextField] {
            func walk(_ v: NSView) -> [NSTextField] { ((v as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + v.subviews.flatMap(walk) }
            return walk(w.contentView!).filter { !$0.visibleRect.isEmpty }.sorted {
                let a = $0.convert($0.bounds, to: nil), b = $1.convert($1.bounds, to: nil)
                return abs(a.midY - b.midY) > 6 ? a.midY > b.midY : a.minX < b.minX
            }
        }
        func middle(_ v: NSView) -> NSPoint { let r = v.convert(v.bounds, to: nil); return NSPoint(x: r.midX, y: r.midY) }
        func held() -> Bool { LetGo.box(in: w) != nil }
        let bare = NSPoint(x: 8, y: 8)
        await wait(2)
        check("the window has the keyboard", w.isKeyWindow)

        if page == "clock" {
            guard let f = fields().first else { return said + ["FAIL no box on the clock"] }
            func mins() -> Int { c.runningSeconds / 60 }
            func near(_ m: Int) -> Bool { abs(mins() - m) <= 1 }
            await click(middle(f)); check("click puts the cursor in", held())
            await type("3:30"); await key("\r", 36); await wait()
            check("Return saves", near(210), "\(mins())"); check("Return leaves the box", !held())
            await click(middle(f)); await type("1:15"); await click(bare)
            check("clicking empty space saves", near(75), "\(mins())"); check("and leaves the box", !held())
            await click(middle(f)); await type("2:20"); await click(NSPoint(x: w.frame.width / 2, y: w.frame.height * 0.72))
            check("clicking the ring saves", near(140), "\(mins())")
            await click(middle(f)); await type("9:99x"); await key("\u{1b}", 53); await wait()
            check("Escape leaves it alone", near(140) && !held(), "\(mins()), held \(held())")
            c.setRunningWorked(minutes: 50); await wait(1.5)
            // A mouse wheel that clicks: slow, quick and hard.
            func pad(_ v: NSView) -> CoilPointer.Pad? { (v as? CoilPointer.Pad) ?? v.subviews.lazy.compactMap(pad).first }
            func notch(_ lines: Double) {
                guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines > 0 ? 1 : -1, wheel2: 0, wheel3: 0) else { return }
                e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: lines)
                if let n = NSEvent(cgEvent: e) { check("a wheel click is not a trackpad", !n.hasPreciseScrollingDeltas, "\(n.scrollingDeltaY)"); pad(w.contentView!)?.scrollWheel(with: n) }
            }
            notch(0.1); await wait(0.9); check("a slow click goes back one day and stays", ClockPane.inFront == -1, "\(ClockPane.inFront)")
            for _ in 0..<3 { notch(1); await wait(0.05) }
            await wait(0.9); check("three quick clicks, three more days", ClockPane.inFront == -4, "\(ClockPane.inFront)")
            notch(-30); await wait(0.9); check("a hard spin is three at most", ClockPane.inFront == -1, "\(ClockPane.inFront)")
            notch(-1); notch(-1); await wait(0.9); check("it stops at today", ClockPane.inFront == 0, "\(ClockPane.inFront)")
            check("the box follows again", f.stringValue == "0:50", f.stringValue); check("nothing jumps back in", !held())
        } else if page == "weekend" {
            // A made-up file whose period ends on the Sunday in question.
            let end = c.currentPeriod.end, monday = StoreController.mondayAfter(end) ?? end
            func row() -> [NSTextField] {
                let all = fields(), hours = all.filter { $0.frame.width < 60 && $0.frame.width > 30 }
                guard let low = hours.map({ middle($0).y }).min() else { return [] }
                return all.filter { abs(middle($0).y - low) < 8 }
            }
            func worked(_ d: Date) -> Int { c.entry(for: d)?.workedMinutes ?? 0 }
            func toMon() -> NSPoint { let n = row().last!, r = n.convert(n.bounds, to: nil); return NSPoint(x: r.maxX + 44, y: r.midY) }
            func box() -> NSTextField { row().first { $0.frame.width < 60 && $0.frame.width > 30 }! }
            guard row().count > 1 else { return said + ["FAIL no Sunday row (\(row().count))"] }
            c.notice = nil; await click(toMon())
            check("an empty day explains itself", c.notice?.before.isEmpty == true, c.notice?.text ?? "nothing said")
            await click(middle(box())); await type("0:16"); await wait(0.6)
            check("0:16 is kept while typing", worked(end) == 16, "\(worked(end))")
            await click(toMon()); await wait(0.8)
            check("straight to the button: Sunday is empty", worked(end) == 0, "\(worked(end))")
            check("Monday has it", worked(monday) == 16, "\(worked(monday)), \(c.notice?.text ?? "nothing said")")
            await click(bare); await wait(1); check("and it stays", worked(monday) == 16 && worked(end) == 0)
            c.undoMove(); await wait(); check("undo brings it back", worked(end) == 16 && worked(monday) == 0)
            c.clearDay(end); await wait(); await click(middle(box())); await type("0:16"); await key("\r", 36); await wait()
            check("with Return first: kept", worked(end) == 16, "\(worked(end))")
            await click(toMon()); await wait(0.6); check("then moved", worked(monday) == 16 && worked(end) == 0, "\(worked(monday)), \(worked(end))")
            // Hours clocked under the wrong employer, as happened for real.
            c.clearDay(monday); let mine = c.selectedJobID
            if let other = c.jobs.first(where: { $0.id != mine }) {
                c.upsert(DayEntry(jobID: other.id, date: end, start: end.addingTimeInterval(7127), end: end.addingTimeInterval(8077)))
                await wait(); await click(toMon()); await wait(0.6)
                check("it offers to bring them over", c.notice?.offer != nil, c.notice?.text ?? "nothing said")
                // The strip sits bottom centre, its button at the right end.
                var hit = false
                for x in stride(from: w.frame.width / 2 + 320, to: w.frame.width / 2 + 60, by: -30) where !hit {
                    await click(NSPoint(x: x, y: 30)); hit = c.notice?.before.isEmpty == false
                }
                check("one press on it moves them", worked(monday) == 16 && c.entry(for: end, jobID: other.id) == nil, "\(worked(monday)), \(c.notice?.text ?? "nothing said")")
            }
        } else {
            func hours() -> [NSTextField] { fields().filter { $0.frame.width < 60 } }
            let day = { (n: Int) in c.entry(for: Calendar.current.date(byAdding: .day, value: n, to: c.currentPeriod.start)!)?.workedMinutes ?? 0 }
            var h = hours(); guard h.count > 3 else { return said + ["FAIL \(h.count) boxes on the timesheet"] }
            await click(middle(h[0])); await type("7.5"); await key("\r", 36); await wait()
            check("Return saves", day(0) == 450, "\(day(0))"); check("Return leaves the box", !held())
            h = hours().filter { abs(middle($0).x - middle(h[0]).x) < 8 }
            check("the box shows the kept figure", h[0].stringValue == Fmt.hours(450), h[0].stringValue)
            await click(middle(h[1])); await type("4"); await click(bare)
            check("clicking empty space saves", day(1) == 240, "\(day(1))"); check("and leaves the box", !held())
            await click(middle(h[2])); await type("5"); await click(middle(h[3]))
            check("clicking another box saves", day(2) == 300, "\(day(2))")
            check("and moves to that box", LetGo.box(in: w) === h[3]); await type("6"); await key("\r", 76); await wait()
            check("Enter on the number pad saves", day(3) == 360 && !held(), "\(day(3))")
            await wait(1.5); check("nothing jumps back in", !held())
        }
        return said
    }
}
