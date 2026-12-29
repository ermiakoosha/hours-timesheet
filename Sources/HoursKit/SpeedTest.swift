import AppKit

/// Turns the coil the way a trackpad would for a few seconds, and says how
/// long the app kept you waiting. Only runs when asked: `--selftest --speed`.
@MainActor
public enum SpeedTest {
    /// Seconds the graphics card spent, added up as pictures finish.
    nonisolated(unsafe) static var gpu = 0.0
    nonisolated(unsafe) static var pictures = 0
    nonisolated static let lock = NSLock()
    nonisolated static func count(_ s: Double) { lock.lock(); gpu += s; pictures += 1; lock.unlock() }

    private static func pad(in v: NSView?) -> CoilPointer.Pad? {
        guard let v else { return nil }
        if let p = v as? CoilPointer.Pad { return p }
        for s in v.subviews { if let p = pad(in: s) { return p } }
        return nil
    }
    private static func cpu() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        func t(_ v: timeval) -> Double { Double(v.tv_sec) + Double(v.tv_usec) / 1e6 }
        return t(u.ru_utime) + t(u.ru_stime)
    }

    public static func run(_ window: NSWindow?, done: @escaping (String) -> Void) {
        guard let pad = pad(in: window?.contentView) else { return done("no coil on this page") }
        // In front of everything, on whichever desktop is showing.
        window?.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window?.level = .screenSaver; window?.orderFrontRegardless()
        var hidden = 0
        let long = 4.0, start = CACurrentMediaTime(), cpu0 = cpu(), drew = SceneRenderer.frames
        lock.lock(); let gpu0 = gpu, pics0 = pictures; lock.unlock()
        var last = start, gaps: [Double] = []
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { t in
            MainActor.assumeIsolated {
                let now = CACurrentMediaTime()
                gaps.append(now - last); last = now
                if window?.occlusionState.contains(.visible) != true { hidden += 1 }
                if now - start > long {
                    t.invalidate()
                    let s = now - start, sorted = gaps.sorted()
                    lock.lock(); let g = gpu - gpu0, n = pictures - pics0; lock.unlock()
                    done(String(format: "%.0f pictures a second, %.1f ms of graphics card each, %.0f%% of a core, waits: usual %.0f ms, slow %.0f ms, worst %.0f ms, covered %d of %d",
                                Double(SceneRenderer.frames - drew) / s, g / Double(max(n, 1)) * 1000, (cpu() - cpu0) / s * 100,
                                sorted[sorted.count / 2] * 1000, sorted[sorted.count * 95 / 100] * 1000, sorted.last! * 1000, hidden, gaps.count))
                    return
                }
                // Back for half the time, then forward again.
                let by: Int32 = now - start < long / 2 ? 9 : -9
                if let c = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: by, wheel2: 0, wheel3: 0),
                   let e = NSEvent(cgEvent: c) { pad.scrollWheel(with: e) }
            }
        }
        RunLoop.main.add(t, forMode: .common)
    }
}
