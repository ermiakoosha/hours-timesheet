import AppKit
import Metal
import QuartzCore
import SwiftUI

// The website's picture, drawn by the graphics card: the same shaders as
// web/site/scene.js, so the coil has the same shape, light and glow in both.
// Unlike the page it draws only when something has changed.

/// Everything one picture depends on. Same state, same picture.
struct SceneState: Equatable {
    /// Just the sky, for the pages without a coil.
    var sky = false
    var center = CGPoint.zero
    var radius: CGFloat = 1
    var focus = 0.0
    var hour = 12.0
    var marks: [CoilMark] = []
    var hover: String?
    /// Seconds since a clock was started or stopped. Past 2.2 it is over.
    var wave = 9.0
    var waveColor = Color.white
    var burst: String?
}

public final class SceneRenderer {
    static let shared = SceneRenderer()
    /// For saved pictures of the window, which can't see what the graphics
    /// card put on the screen: draw into the view itself instead.
    public static var still = false

    /// How many times the screen has been drawn, for the self-test.
    public static var frames = 0

    private let device: MTLDevice, queue: MTLCommandQueue
    private let tubePipe, glowPipe, dotPipe, addPipe, blurPipe, skyPipe, backPipe, cloudPipe, shrinkPipe: MTLRenderPipelineState
    private let near, flat: MTLDepthStencilState
    private let grid, index: MTLBuffer
    private let indexCount: Int
    /// What a picture of one size is drawn with. Moving and resting pictures
    /// differ in size, so both sets are kept.
    private struct Desk { let msaa, depth: MTLTexture }
    private var desks: [Int: Desk] = [:], glows: [Int: [MTLTexture]] = [:], clouds: [Int: MTLTexture] = [:]
    private var colours: [Color: SIMD3<Float>] = [:]
    /// Pictures are made here, one at a time, so the window never waits.
    let work = DispatchQueue(label: "hours.picture", qos: .userInteractive)
    var gpu: MTLDevice { device }
    static let format = MTLPixelFormat.bgra8Unorm

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let lib = try device.makeLibrary(source: Self.shaders, options: nil)
            enum Mix { case none, over, add }
            func pipe(_ v: String, _ f: String, _ mix: Mix, samples: Int, depth: Bool, format: MTLPixelFormat = SceneRenderer.format) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = lib.makeFunction(name: v); d.fragmentFunction = lib.makeFunction(name: f)
                d.rasterSampleCount = samples
                if depth { d.depthAttachmentPixelFormat = .depth32Float }
                let c = d.colorAttachments[0]!
                c.pixelFormat = format
                if mix != .none {
                    c.isBlendingEnabled = true
                    c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
                    c.destinationRGBBlendFactor = mix == .add ? .one : .oneMinusSourceAlpha
                    c.destinationAlphaBlendFactor = mix == .add ? .one : .oneMinusSourceAlpha
                }
                return try device.makeRenderPipelineState(descriptor: d)
            }
            tubePipe = try pipe("tube_v", "tube_f", .over, samples: 4, depth: true)
            glowPipe = try pipe("tube_v", "tube_f", .add, samples: 1, depth: false)
            dotPipe = try pipe("dot_v", "dot_f", .over, samples: 4, depth: true)
            addPipe = try pipe("quad_v", "add_f", .add, samples: 4, depth: true)
            blurPipe = try pipe("quad_v", "blur_f", .none, samples: 1, depth: false)
            skyPipe = try pipe("quad_v", "sky_f", .none, samples: 1, depth: false)
            backPipe = try pipe("quad_v", "sky_f", .none, samples: 4, depth: true)
            cloudPipe = try pipe("quad_v", "cloud_f", .none, samples: 1, depth: false, format: .rg16Float)
            shrinkPipe = try pipe("quad_v", "shrink_f", .none, samples: 1, depth: false)
        } catch {
            NSLog("Hours: the picture can't be drawn: \(error)")
            return nil
        }
        func stencil(_ on: Bool) -> MTLDepthStencilState? {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = on ? .lessEqual : .always; d.isDepthWriteEnabled = on
            return device.makeDepthStencilState(descriptor: d)
        }

        // One tube, bent once for every day.
        let sides = 14, long = 96, cap = 7
        var stations: [(Float, Float, Float)] = []
        for i in 0...cap { let a = Float(i) / Float(cap) * .pi / 2; stations.append((0, -cos(a), sin(a))) }
        for i in 1..<long { stations.append((Float(i) / Float(long), 0, 1)) }
        for i in stride(from: cap, through: 0, by: -1) { let a = Float(i) / Float(cap) * .pi / 2; stations.append((1, cos(a), sin(a))) }
        var points: [SIMD4<Float>] = [], order: [UInt16] = []
        for (i, s) in stations.enumerated() {
            for j in 0...sides { points.append(.init(s.0, s.1, s.2, Float(j) / Float(sides) * 2 * .pi)) }
            guard i > 0 else { continue }
            for j in 0..<sides {
                let a = UInt16((i - 1) * (sides + 1) + j), b = a + UInt16(sides + 1)
                order += [a, b, a + 1, a + 1, b, b + 1]
            }
        }
        guard let n = stencil(true), let f = stencil(false),
              let g = device.makeBuffer(bytes: points, length: points.count * 16),
              let x = device.makeBuffer(bytes: order, length: order.count * 2) else { return nil }
        near = n; flat = f; grid = g; index = x; indexCount = order.count
        self.device = device; self.queue = queue
    }

    private struct Uniforms { var cam, shift, anim, eye, look, page: SIMD4<Float> }
    private struct SkyUniforms { var top, mid, low, sun, rip, ripColor: SIMD4<Float> }
    private struct TubeItem { var seg, look, more: SIMD4<Float> }
    private struct DotItem { var place, seed, color: SIMD4<Float> }

    private func rgb(_ c: Color) -> SIMD3<Float> {
        if let known = colours[c] { return known }
        let v = Self.convert(c)
        if colours.count > 200 { colours = [:] }
        colours[c] = v
        return v
    }
    private static func convert(_ c: Color) -> SIMD3<Float> {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .white
        return .init(Float(n.redComponent), Float(n.greenComponent), Float(n.blueComponent))
    }
    private static func rnd(_ i: Int) -> Float { let x = sin(Double(i) * 127.1 + 11.7) * 43758.5453; return Float(x - x.rounded(.down)) }

    private func tubes(_ s: SceneState, night: Float) -> [TubeItem] {
        var out: [TubeItem] = []
        func push(_ n: Int, _ a: Double, _ b: Double, _ lane: Double, _ c: SIMD3<Float>, _ thick: Float, _ alpha: Float, _ glow: Float, _ hot: Bool) {
            guard b - a > 0.01 else { return }
            out.append(TubeItem(seg: .init(Float(n), Float(a), Float(b), Float(lane)), look: .init(c, thick), more: .init(alpha, glow, hot ? 1 : 0, 0)))
        }
        let lo = s.focus - CoilCamera.far - 2, hi = s.focus + 1.2, cal = Calendar.current, today = Date()
        let rest = (0..<7).map { n in cal.date(byAdding: .day, value: n, to: today).map(cal.isDateInWeekend) ?? false }
        for n in Int(lo.rounded(.up))...Int(hi.rounded(.down)) {
            let weekend = rest[((n % 7) + 7) % 7]
            push(n, 0, 24, 0, .init(0.82, 0.9, 1), n == Int(s.focus.rounded()) ? 0.0075 : 0.0055, weekend ? 0.16 : 0.34, 0.12, false)
        }
        let near = s.marks.filter { Double($0.day) >= lo && Double($0.day) <= hi }.sorted { ($0.day, $0.from) < ($1.day, $1.from) }
        for m in near {
            let c = rgb(m.color), hot = s.hover == m.id
            if m.live { push(m.day, m.from, m.to, m.lane, c, 0.06, 1, 1.1, hot); continue }
            let solid = min(m.to, m.from + m.worked)
            if m.to - solid > 0.05 { push(m.day, m.from, m.to, m.lane, c, 0.014, 0.55, 0.15, hot) }
            push(m.day, m.from, solid, m.lane, c, 0.05, 1, 0.35 + night * 0.3, hot)
        }
        return out
    }

    private func dots(_ s: SceneState) -> [DotItem] {
        var out: [DotItem] = []
        for n in Int((s.focus - 1).rounded(.up))...Int((s.focus + 0.9).rounded(.down)) {
            for h in 0..<24 where h % 12 != 6 {
                out.append(DotItem(place: .init(Float(n), Float(h), 0, 0), seed: .init(0, 0, 0, h % 6 != 0 ? 0.012 : 0.026), color: .init(0.85, 0.92, 1, 1)))
            }
        }
        out.append(DotItem(place: .init(0, Float(s.hour), 0, 2), seed: .init(0, 0, 0, 0.62), color: .init(1, 1, 1, 1)))
        if s.wave < 2.2, let m = s.marks.first(where: { $0.id == s.burst }) {
            let c = rgb(m.color) * 0.8 + 0.15
            for i in 0..<260 {
                let at = Float(m.from) + Float(m.to - m.from) * Self.rnd(i + 5)
                out.append(DotItem(place: .init(Float(m.day), at, Float(m.lane), 3),
                                   seed: .init(Self.rnd(i), Self.rnd(i + 91), Self.rnd(i + 37), 0.035 + 0.06 * Self.rnd(i + 11)),
                                   color: i % 3 == 0 ? .init(1, 0.95, 0.85, 1) : .init(c, 1)))
            }
        }
        return out
    }

    private func texture(_ w: Int, _ h: Int, _ f: MTLPixelFormat, samples: Int = 1) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false)
        d.usage = samples > 1 ? .renderTarget : [.renderTarget, .shaderRead]
        // Only ever needed while drawing, so it need not take up memory.
        d.storageMode = samples > 1 && device.supportsFamily(.apple1) ? .memoryless : .private
        if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples }
        return device.makeTexture(descriptor: d)
    }

    /// Puts one picture on the screen. Call it on `work`.
    /// `detail` above the layer's own is drawn large and shrunk, for clean edges.
    func present(_ s: SceneState, size: CGSize, on layer: CAMetalLayer, detail: CGFloat, own: CGFloat, done: @escaping (Bool) -> Void) {
        guard let d = layer.nextDrawable() else { return done(false) }
        var target = d.texture
        if detail > own * 1.01, let big = texture(Int((size.width * detail).rounded()), Int((size.height * detail).rounded()), Self.format) { target = big }
        guard let cmd = encode(s, size: size, into: target) else { return done(false) }
        if target !== d.texture {
            let p = MTLRenderPassDescriptor()
            p.colorAttachments[0].texture = d.texture; p.colorAttachments[0].loadAction = .dontCare; p.colorAttachments[0].storeAction = .store
            guard let e = cmd.makeRenderCommandEncoder(descriptor: p) else { return done(false) }
            e.setRenderPipelineState(shrinkPipe); e.setFragmentTexture(target, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e.endEncoding()
        }
        cmd.addCompletedHandler { SpeedTest.count($0.gpuEndTime - $0.gpuStartTime); done(true) }
        cmd.present(d)
        cmd.commit()
    }

    /// Draws into `out`, which stands for a window of `size` points.
    func encode(_ s: SceneState, size: CGSize, into out: MTLTexture) -> MTLCommandBuffer? {
        guard size.width > 1, size.height > 1, let cmd = queue.makeCommandBuffer() else { return nil }
        let W = Float(size.width), H = Float(size.height), night = Float(SkyTone.night(s.hour))
        func pass(_ t: MTLTexture) -> MTLRenderPassDescriptor {
            let p = MTLRenderPassDescriptor(), c = p.colorAttachments[0]!
            c.texture = t; c.loadAction = .clear; c.clearColor = MTLClearColorMake(0, 0, 0, 0); c.storeAction = .store
            return p
        }
        // The sky, lit from wherever the sun or moon is on the coil.
        let t = SkyTone.at(s.hour)
        let sun = s.sky ? nil : CoilCamera(center: s.center, radius: s.radius, focus: s.focus).spot(0, s.hour)
        var air = SkyUniforms(top: .init(rgb(t.top), Float(t.stars)), mid: .init(rgb(t.mid), W / H),
                              low: .init(rgb(t.low), Float(s.hour) * 40), sun: .init(0.7, 0.7, 0.3, night),
                              rip: .init(Float(s.center.x) / W, 1 - Float(s.center.y) / H, Float(s.wave), s.sky || s.wave >= 2.4 ? 0 : exp(-Float(s.wave) * 1.3)),
                              ripColor: .init(rgb(s.waveColor), Float(s.focus) * 0.35))
        if let sun { air.sun = .init(Float(sun.point.x) / W, 1 - Float(sun.point.y) / H, 0.3 + 0.7 * Float(CoilCamera.fade(sun.ago)), night) }
        // Clouds have no edges, so they are worked out small and stretched.
        let cw = max(2, Int(size.width / 3)), ch = max(2, Int(size.height / 3)), cloudKey = cw << 20 | ch
        if clouds[cloudKey] == nil {
            if clouds.count > 2 { clouds = [:] }
            clouds[cloudKey] = texture(cw, ch, .rg16Float)
        }
        guard let cloud = clouds[cloudKey], let ce = cmd.makeRenderCommandEncoder(descriptor: pass(cloud)) else { return nil }
        ce.setRenderPipelineState(cloudPipe); ce.setFragmentBytes(&air, length: MemoryLayout<SkyUniforms>.stride, index: 0)
        ce.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); ce.endEncoding()
        if s.sky {
            guard let e = cmd.makeRenderCommandEncoder(descriptor: pass(out)) else { return nil }
            e.setRenderPipelineState(skyPipe); e.setFragmentTexture(cloud, index: 0); e.setFragmentBytes(&air, length: MemoryLayout<SkyUniforms>.stride, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e.endEncoding()
            return cmd
        }

        // Tied to the window, not to the detail, so the glow is the same size
        // whether the coil is moving or at rest.
        let gw = max(2, Int(size.width / 2)), gh = max(2, Int(size.height / 2)), glowKey = gw << 20 | gh
        if glows[glowKey] == nil {
            if glows.count > 2 { glows = [:] }
            glows[glowKey] = [texture(gw, gh, Self.format), texture(gw, gh, Self.format)].compactMap { $0 }
        }
        let deskKey = out.width << 20 | out.height
        if desks[deskKey] == nil, let a = texture(out.width, out.height, Self.format, samples: 4), let b = texture(out.width, out.height, .depth32Float, samples: 4) {
            if desks.count > 2 { desks = [:] }
            desks[deskKey] = Desk(msaa: a, depth: b)
        }
        let items = tubes(s, night: night), points = dots(s)
        guard let glow = glows[glowKey], glow.count == 2, let desk = desks[deskKey], let tubeBuf = device.makeBuffer(bytes: items, length: items.count * MemoryLayout<TubeItem>.stride),
              let dotBuf = device.makeBuffer(bytes: points, length: points.count * MemoryLayout<DotItem>.stride) else { return nil }

        let D = Float(CoilCamera.distance), r = Float(s.radius)
        let sx = Float(s.center.x) / W * 2 - 1, sy = 1 - Float(s.center.y) / H * 2
        var u = Uniforms(cam: .init(0, Float(CoilCamera.eyeY), D * r / (W / 2), D * r / (H / 2)),
                         shift: .init(sx, sy, Float(CoilCamera.sweep.x), Float(CoilCamera.sweep.y)),
                         anim: .init(Float(s.focus), 0, Float(s.wave), s.wave < 2.3 ? 1 : 0),
                         eye: .init(sx, sy, r / (W / 2), r / (H / 2)),
                         look: .init(Float(CoilCamera.bend), night, 1.3, Float(s.wave)),
                         page: .init(1, Float(out.width) / W, Float(out.height), W / H))
        func uniforms(_ e: MTLRenderCommandEncoder) {
            e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0); e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        }
        func drawTubes(_ e: MTLRenderCommandEncoder) {
            uniforms(e); e.setVertexBuffer(grid, offset: 0, index: 1); e.setVertexBuffer(tubeBuf, offset: 0, index: 2)
            e.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16, indexBuffer: index, indexBufferOffset: 0, instanceCount: items.count)
        }

        // 1. What glows, small and blurred.
        guard let e = cmd.makeRenderCommandEncoder(descriptor: pass(glow[0])) else { return nil }
        e.setRenderPipelineState(glowPipe); drawTubes(e); e.endEncoding()
        for spread in [Float(1), 2.6] {
            for i in 0..<2 {
                guard let e = cmd.makeRenderCommandEncoder(descriptor: pass(glow[1 - i])) else { return nil }
                var d = i == 0 ? SIMD2<Float>(spread / Float(gw), 0) : SIMD2<Float>(0, spread / Float(gh))
                e.setRenderPipelineState(blurPipe); e.setFragmentTexture(glow[i], index: 0); e.setFragmentBytes(&d, length: 8, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e.endEncoding()
            }
        }

        // 2. The page: sky, coil, lights, glow. All in one solid picture: the
        // screen can't be trusted to add light to a layer underneath.
        let p = pass(desk.msaa)
        p.colorAttachments[0].resolveTexture = out; p.colorAttachments[0].storeAction = .multisampleResolve
        p.depthAttachment.texture = desk.depth; p.depthAttachment.loadAction = .clear; p.depthAttachment.clearDepth = 1; p.depthAttachment.storeAction = .dontCare
        guard let e = cmd.makeRenderCommandEncoder(descriptor: p) else { return nil }
        u.look.z = 1; u.page.x = 0
        e.setRenderPipelineState(backPipe); e.setFragmentTexture(cloud, index: 0); e.setDepthStencilState(flat); e.setFragmentBytes(&air, length: MemoryLayout<SkyUniforms>.stride, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.setRenderPipelineState(tubePipe); e.setDepthStencilState(near); drawTubes(e)
        e.setRenderPipelineState(dotPipe); e.setDepthStencilState(flat); uniforms(e); e.setVertexBuffer(dotBuf, offset: 0, index: 1)
        e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: points.count)
        var k = Float(0.3) + night * 0.16
        e.setRenderPipelineState(addPipe); e.setFragmentTexture(glow[0], index: 0); e.setFragmentBytes(&k, length: 4, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e.endEncoding()
        return cmd
    }

    /// The same picture as an ordinary image.
    func image(_ s: SceneState, size: CGSize, scale: CGFloat) -> CGImage? {
        let w = Int(size.width * scale), h = Int(size.height * scale)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.format, width: w, height: h, mipmapped: false)
        d.usage = .renderTarget; d.storageMode = .shared
        guard w > 1, h > 1, let t = device.makeTexture(descriptor: d), let cmd = encode(s, size: size, into: t) else { return nil }
        cmd.commit(); cmd.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        t.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        guard let data = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Puts a scene on the screen, and leaves it alone until it changes.
struct SceneView: NSViewRepresentable {
    let state: SceneState
    func makeNSView(context: Context) -> Plate { Plate(sky: state.sky) }
    func updateNSView(_ v: Plate, context: Context) { v.show(state) }

    final class Plate: NSView {
        private var state: SceneState?, drawn: SceneState?, drawnSize = CGSize.zero, drawnScale: CGFloat = 0
        /// Whether what is on the screen has the resting picture's detail.
        private var sharp = false, moved = 0.0
        /// Pictures being made. Two at a time keeps them coming without a queue.
        private var making = 0
        private var link: CADisplayLink?
        private let sky: Bool, still = SceneRenderer.still
        private var watch: NSObjectProtocol?

        init(sky: Bool) {
            self.sky = sky
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = still ? .onSetNeedsDisplay : .never
        }
        required init?(coder: NSCoder) { nil }
        deinit { watch.map(NotificationCenter.default.removeObserver) }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func makeBackingLayer() -> CALayer {
            guard !still, let r = SceneRenderer.shared else { return super.makeBackingLayer() }
            let l = CAMetalLayer()
            l.device = r.gpu; l.pixelFormat = SceneRenderer.format; l.framebufferOnly = true
            l.isOpaque = true; l.maximumDrawableCount = 3; l.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            return l
        }

        func show(_ s: SceneState) { state = s; refresh() }
        override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); refresh() }
        override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); refresh() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watch.map(NotificationCenter.default.removeObserver); watch = nil
            link?.invalidate(); link = nil
            if let window {
                watch = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in self?.refresh() }
            }
            refresh()
        }

        /// Twice the screen's own detail on an ordinary monitor, shrunk on the
        /// way to the screen: that is what makes the edges clean there.
        private var detail: CGFloat {
            let own = window?.backingScaleFactor ?? 2, area = bounds.width * bounds.height
            return sky ? own : max(own, min(2, sqrt(9e6 / max(area, 1))))
        }

        private var own: CGFloat { window?.backingScaleFactor ?? 2 }
        private var stale: Bool { state != drawn || drawnSize != bounds.size || drawnScale != own }
        private var seen: Bool { window?.occlusionState.contains(.visible) ?? false }

        private var later: DispatchWorkItem?
        private func refresh() {
            guard let state, bounds.width > 1, bounds.height > 1, window != nil else { return }
            if still { if state != drawn { drawn = state; needsDisplay = true }; return }
            later?.cancel(); later = nil
            guard stale || !sharp else { return }
            // The first one straight away, so the window never opens empty.
            if drawn == nil { return paint(sharp: true, wait: true) }
            // Covered by other windows: skip the movement and draw only where
            // it ends up, so what is uncovered later is already right.
            guard seen else {
                let w = DispatchWorkItem { [weak self] in self?.paint(sharp: true) }
                later = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
                return
            }
            if link == nil {
                let l = displayLink(target: self, selector: #selector(step))
                // Plenty for a turning coil, and half the work of every refresh
                // on a 144 Hz monitor.
                l.preferredFrameRateRange = CAFrameRateRange(minimum: 48, maximum: 80, preferred: 72)
                l.add(to: .main, forMode: .common)
                link = l
            }
            link?.isPaused = false
        }

        /// Once per refresh, and only while something is changing. Plain
        /// detail while it moves, full detail as soon as it rests.
        @objc private func step() {
            guard making < 2 else { return }
            let now = CACurrentMediaTime()
            if !seen { link?.isPaused = true; if stale || !sharp { refresh() }; return }
            if stale {
                let turning = drawn.map { d in state.map { d.focus != $0.focus || d.wave != $0.wave || d.radius != $0.radius || d.center != $0.center } ?? false } ?? true
                if turning || drawnSize != bounds.size { moved = now }
                paint(sharp: now - moved > 0.12)
            } else if !sharp {
                if now - moved > 0.12 { paint(sharp: true) }
            } else {
                link?.isPaused = true
            }
        }

        private func paint(sharp want: Bool, wait: Bool = false) {
            guard making < 2, let state, bounds.width > 1, bounds.height > 1, let l = layer as? CAMetalLayer, let r = SceneRenderer.shared else { return }
            let size = bounds.size, own = self.own, k = want ? detail : own
            let px = CGSize(width: (size.width * own).rounded(), height: (size.height * own).rounded())
            if l.contentsScale != own { l.contentsScale = own }
            if l.drawableSize != px { l.drawableSize = px }
            drawn = state; drawnSize = size; drawnScale = own; sharp = want; making += 1
            let job = { [weak self] in
                r.present(state, size: size, on: l, detail: k, own: own) { ok in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.making -= 1
                        if ok { SceneRenderer.frames += 1 } else { self.sharp = false }
                        if self.stale || !self.sharp { self.refresh() }
                    }
                }
            }
            if wait { r.work.sync(execute: job) } else { r.work.async(execute: job) }
        }

        override func draw(_ dirty: NSRect) {
            guard still, let state, let g = NSGraphicsContext.current?.cgContext,
                  let i = SceneRenderer.shared?.image(state, size: bounds.size, scale: 2) else { return }
            g.saveGState(); g.translateBy(x: 0, y: bounds.height); g.scaleBy(x: 1, y: -1)
            g.draw(i, in: bounds)
            g.restoreGState()
        }
    }
}

extension SceneRenderer {
    static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    constant float PITCH = 0.4, DIST = 3.5, TAU = 6.2831853;
    struct U { float4 cam, shift, anim, eye, look, page; };   // look: bend, night, fat, burst.  page: glow pass, detail, height, aspect
    struct Tube { float4 seg, look, more; };                  // seg: day, from, to, lane.  look: colour, thickness.  more: alpha, glow, hot
    struct Dot { float4 place, seed, color; };                // place: day, hour, lane, kind

    float sOf(constant U& u, float n, float h) { return u.anim.x - n + 1. - h / 24.; }
    float waveAt(constant U& u, float s) { float d = s - u.anim.z * 16.; return u.anim.w * exp(-d * d * .35) * exp(-u.anim.z * .9); }
    float3 place(constant U& u, float n, float h, float lane, float2 tube, thread float3& nrm) {
        float s = sOf(u, n, h), bend = u.look.x, al = max(s, 0.) * bend, R = PITCH / bend; float2 d = u.shift.zw;
        float3 c = float3(d * R * (1. - cos(al)), -R * sin(al) - min(s, 0.) * PITCH);
        float3 a = float3(d * cos(al), sin(al)), b = float3(-d.y, d.x, 0.), t = float3(d * sin(al), -cos(al));
        float phi = (h - 12.) / 24. * TAU; float2 rn = float2(sin(phi), cos(phi)), e = float2(-d.y, d.x);
        float2 q = rn * (1. + lane * .135) * (1. + max(-s, 0.) * .9) * (1. + waveAt(u, s) * .34);
        float3 nr = dot(rn, d) * a + dot(rn, e) * b;
        nrm = normalize(tube.x * nr + tube.y * t + 1e-5);
        return c + dot(q, d) * a + dot(q, e) * b + tube.x * nr + tube.y * t;
    }
    float4 project(constant U& u, float3 p) {
        float3 eye = float3(u.cam.xy, DIST), f = normalize(-eye), r = normalize(cross(f, float3(0, 1, 0))), up = cross(r, f);
        float3 v = p - eye; float w = max(dot(v, f), .05);
        return float4(float2(dot(v, r) * u.cam.z, dot(v, up) * u.cam.w) / w + u.shift.xy, w / 60., w);
    }
    // The clear space kept behind the words.
    float clearing(constant U& u, float2 p, float front) { return mix(smoothstep(.80, 1., length((p - u.eye.xy) / u.eye.zw)), 1., front); }

    struct TubeOut { float4 pos [[position]]; float3 n, v; float4 c; float glow; float2 p; float front; };
    vertex TubeOut tube_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant U& u [[buffer(0)]],
                          const device float4* grid [[buffer(1)]], const device Tube* tubes [[buffer(2)]]) {
        float4 g = grid[vid]; Tube t = tubes[iid]; TubeOut o;
        float s = sOf(u, t.seg.x, mix(t.seg.y, t.seg.z, g.x)), hot = t.more.z, wave = waveAt(u, s);
        float r = t.look.w * (1. + wave * 1.6) * (1. + hot * .45) * u.look.z;
        float inset = min(r / (TAU / 24.), (t.seg.z - t.seg.y) * .5);
        float h = mix(t.seg.y + inset, t.seg.z - inset, g.x) + g.y * inset;
        float3 n, p = place(u, t.seg.x, h, t.seg.w, float2(cos(g.w), sin(g.w)) * r * g.z, n);
        float4 c = project(u, p);
        o.pos = float4(c.xyz, 1.); o.n = n; o.v = normalize(float3(u.cam.xy, DIST) - p);
        float fade = smoothstep(-1., -.05, s) * (1. - smoothstep(22., 38., s));
        o.c = float4(mix(t.look.rgb, float3(1), hot * .35), t.more.x * fade);
        o.glow = t.more.y + hot * .8 + wave * 2.5; o.p = c.xy; o.front = smoothstep(1.6, .9, s);
        return o;
    }
    fragment float4 tube_f(TubeOut i [[stage_in]], constant U& u [[buffer(0)]]) {
        float a = i.c.a * clearing(u, i.p, i.front); if (a < .004) discard_fragment();
        if (u.page.x > .5) return float4(i.c.rgb * i.glow * a, a);
        float3 n = normalize(i.n), l = normalize(float3(-.35, .8, .55));
        float df = max(dot(n, l), 0.), rim = pow(max(1. - abs(dot(n, i.v)), 0.), 2.5), sp = pow(max(dot(n, normalize(l + i.v)), 0.), 90.);
        float3 c = i.c.rgb * (mix(.86, .56, u.look.y) + .40 * df + min(i.glow, 1.6) * .10) + rim * mix(float3(.75, .88, 1.), i.c.rgb, .6) * .36 + sp * .8;
        return float4(min(c, 1.) * a, a);
    }

    struct DotOut { float4 pos [[position]]; float size [[point_size]]; float4 c; float kind; float2 p; float front; };
    vertex DotOut dot_v(uint vid [[vertex_id]], constant U& u [[buffer(0)]], const device Dot* dots [[buffer(1)]]) {
        Dot t = dots[vid]; DotOut o; float k = t.place.w, s = sOf(u, t.place.x, t.place.y), a = 1., size = t.seed.w; float3 n;
        float3 p = place(u, t.place.x, t.place.y, k < .5 ? -.42 : t.place.z, float2(0), n);
        if (k < .5) a = mix(.5, .12, smoothstep(0., 3., s));
        else if (k > 2.5) { float g = u.look.w; float3 v = normalize(t.seed.xyz - .5) * (1.2 + t.seed.x * 2.4);
            p += v * (1. - exp(-g * 2.2)) * .75 - float3(0, g * g * .32, 0); a = clamp(1.3 - g * .8, 0., 1.); size *= clamp(1.5 - g * .5, 0., 1.5); }
        a *= smoothstep(-.9, -.05, s) * (1. - smoothstep(16., 26., s));
        float4 c = project(u, p); o.pos = float4(c.xyz, 1.);
        o.size = a < .004 ? 0. : min(max(size * u.cam.w * u.page.z * .5 / c.w, k < .5 ? 1.6 * u.page.y : 1.), 500.);
        o.c = float4(t.color.rgb, a); o.kind = k; o.p = c.xy; o.front = k < .5 ? smoothstep(1.6, .9, s) : 1.;
        return o;
    }
    fragment float4 dot_f(DotOut i [[stage_in]], float2 at [[point_coord]], constant U& u [[buffer(0)]]) {
        float2 q = at * 2. - 1.; float d = length(q), a = i.c.a * clearing(u, i.p, i.front), night = u.look.y;
        if (i.kind > 1.5 && i.kind < 2.5) {
            // Now: a plain dot, the same shape day and night.
            float disc = smoothstep(.27, .24, d), halo = exp(-d * d * 7.) * .45 * smoothstep(1., .6, d);
            float3 col = mix(float3(1., .93, .70), float3(1.), night); float body = disc;
            return float4(col * (body + halo * (1. - disc)), body + halo * (1. - disc) * .3) * a;
        }
        float k = i.kind < .5 ? smoothstep(1., .5, d) : exp(-d * d * 4.) * smoothstep(1., .7, d);
        return float4(i.c.rgb * k * a, i.kind < .5 ? k * a : 0.);
    }

    struct Quad { float4 pos [[position]]; float2 uv; };      // uv from the top left
    vertex Quad quad_v(uint i [[vertex_id]]) { float2 v = float2((i << 1) & 2, i & 2); return { float4(v * 2. - 1., 0., 1.), float2(v.x, 1. - v.y) }; }
    constexpr sampler soft(filter::linear, address::clamp_to_edge);
    fragment float4 blur_f(Quad i [[stage_in]], texture2d<float> t [[texture(0)]], constant float2& d [[buffer(0)]]) {
        float4 s = t.sample(soft, i.uv) * .227;
        s += (t.sample(soft, i.uv + d * 1.385) + t.sample(soft, i.uv - d * 1.385)) * .316;
        return s + (t.sample(soft, i.uv + d * 3.231) + t.sample(soft, i.uv - d * 3.231)) * .0703;
    }
    fragment float4 add_f(Quad i [[stage_in]], texture2d<float> t [[texture(0)]], constant float& k [[buffer(0)]]) {
        float3 c = t.sample(soft, i.uv).rgb * k; return float4(c / (1. + c * .8), 0.);
    }
    // top.w stars, mid.w aspect, low.w time.  sun: x, y from below, strength, night.
    // rip: x, y from below, age, strength.  ripColor.w: how far the days have been turned.
    struct SkyU { float4 top, mid, low, sun, rip, ripColor; };
    float h2(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
    float ns(float2 p) { float2 i = floor(p), f = fract(p); f = f * f * (3. - 2. * f);
        return mix(mix(h2(i), h2(i + float2(1, 0)), f.x), mix(h2(i + float2(0, 1)), h2(i + float2(1, 1)), f.x), f.y); }
    float fb(float2 p) { float a = .5, s = 0.; for (int i = 0; i < 4; i++) { s += a * ns(p); p = p * 2.03 + 7.1; a *= .5; } return s; }
    fragment float2 cloud_f(Quad i [[stage_in]], constant SkyU& u [[buffer(0)]]) {
        float2 p = float2(i.uv.x * u.mid.w, 1. - i.uv.y); float time = u.low.w;
        float f = fb(float2(p.x * 1.1 + u.ripColor.w * .05, p.y * 2.6 - time * .012));
        return float2(f, fb(float2(p.x * 2.2 - time * .016, p.y * .9) + f * 1.6));
    }
    fragment float4 shrink_f(Quad i [[stage_in]], texture2d<float> t [[texture(0)]]) { return float4(t.sample(soft, i.uv).rgb, 1.); }
    fragment float4 sky_f(Quad i [[stage_in]], texture2d<float> clouds [[texture(0)]], constant SkyU& u [[buffer(0)]]) {
        float stars = u.top.w; float2 v = float2(i.uv.x, 1. - i.uv.y), p = float2(v.x * u.mid.w, v.y), rc = float2(u.rip.x * u.mid.w, u.rip.y);
        float2 c = float2(u.sun.x * u.mid.w, u.sun.y), p0 = p; float drift = u.ripColor.w;
        float x9 = (length(p - rc) - u.rip.z * 1.5) * 9., ring = exp(-x9 * x9) * u.rip.w; p += normalize(p - rc + 1e-4) * ring * .03;
        float3 col = mix(u.low.rgb, u.mid.rgb, smoothstep(0., .42, p.y)); col = mix(col, u.top.rgb, smoothstep(.38, 1., p.y));
        float2 fg = clouds.sample(soft, float2(p.x / u.mid.w, 1. - p.y)).rg; float f = fg.x, g = fg.y;
        col += (u.low.rgb * .55 + u.mid.rgb * .6) * pow(g, 2.6) * mix(.34, .62, stars); col *= .90 + .2 * f;
        if (stars > .01) for (int k = 0; k < 2; k++) { float2 q = p * (k == 0 ? 46. : 92.) + float2(drift * (k == 0 ? .9 : .5), 0.), id = floor(q); float r = h2(id + float(k) * 17.);
            if (r > .93) { float2 e = fract(q) - .5 - (float2(h2(id + 3.), h2(id + 9.)) - .5) * .6; float tw = .6 + .4 * sin(r * 90.);
                col += float3(.86, .92, 1.) * smoothstep(.10, .0, length(e)) * tw * stars * (r - .93) * 13. * smoothstep(.0, .5, p.y + .15); } }
        float sd = length(p0 - c);
        col += mix(float3(1., .78, .48), float3(.42, .5, .9), step(.5, u.sun.w)) * (exp(-sd * sd * 7.) * .34 + exp(-sd * 2.6) * .16) * u.sun.z;
        col += u.ripColor.rgb * ring * .42;
        return float4(col + (h2(i.pos.xy) - .5) / 200., 1.);
    }
    """
}
