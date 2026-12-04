import AppKit
import Metal

/// Debug mode that measures how smoothly the canvas moves. Started with SPRAWL_BENCHMARK=<folder for the results>.
/// It opens test drawings in its own data folder and moves them quickly back and forth by itself, the way a trackpad
/// does, then writes one line per frame of the screen. Its window can't be seen and never takes the keyboard or the mouse,
/// so the Mac can be used meanwhile. SPRAWL_BENCHMARK_VISIBLE=1 shows it faintly, which also measures which frames
/// macOS really showed. Optional: SPRAWL_BENCHMARK_RUNS=empty,normal,full,page (the drawings),
/// SPRAWL_BENCHMARK_HZ=120 (trackpad events per second), SPRAWL_BENCHMARK_SECONDS=6.
final class Benchmark {
    static let folder = ProcessInfo.processInfo.environment["SPRAWL_BENCHMARK"]
    static var isOn: Bool { folder != nil }

    private struct Frame {
        var timestamp, target, called: CFTimeInterval
        var x, ideal: CGFloat
        var events: Int
        var missing: Int            // tiles on screen that should show something but are not drawn yet
        var probeMs: Double         // time the measuring itself took
        var presented: CFTimeInterval = 0
    }

    private let window: NSWindow
    private let canvas: CanvasView
    private let out: URL
    private var runs: [String]
    private let eventRate: Double
    private let seconds: Double
    private var timing: [Double] = []
    /// Only a window that can be seen is really drawn by macOS, which is needed to learn which frames were shown.
    /// Off by default: the window can't be seen at all then.
    private let visible: Bool

    private var frames: [Frame] = []
    private var passes: [TileRenderer.PassTiming] = []
    private var busy: [(start: CFTimeInterval, end: CFTimeInterval)] = []
    private var busySince: CFTimeInterval?
    private var observer: CFRunLoopObserver?
    private var driver: DispatchSourceTimer?
    private var started: CFTimeInterval = 0
    private var lastPosition = CGPoint.zero, rest = CGPoint.zero
    private var eventsSinceFrame = 0
    private var eventMs: [Double] = []
    private var startOrigin = CGPoint.zero
    private var occupied: Set<[Int]> = []
    private var report: [String] = []

    private let device = MTLCreateSystemDefaultDevice()!
    private lazy var commands = device.makeCommandQueue()!
    private let marker = CAMetalLayer()
    private let presentedLock = NSLock()
    private var presentedTimes: [Int: CFTimeInterval] = [:]

    private static var running: Benchmark?

    static func start(window: NSWindow, canvas: CanvasView) {
        running = Benchmark(window: window, canvas: canvas)
        running?.next()
    }

    private init(window: NSWindow, canvas: CanvasView) {
        self.window = window
        self.canvas = canvas
        let env = ProcessInfo.processInfo.environment
        out = URL(fileURLWithPath: Benchmark.folder!, isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        runs = (env["SPRAWL_BENCHMARK_RUNS"] ?? "empty,normal,full").split(separator: ",").map(String.init)
        eventRate = Double(env["SPRAWL_BENCHMARK_HZ"] ?? "") ?? 120
        seconds = Double(env["SPRAWL_BENCHMARK_SECONDS"] ?? "") ?? 6
        visible = env["SPRAWL_BENCHMARK_VISIBLE"] == "1"
        if let delay = Double(env["SPRAWL_BENCHMARK_DELAY_MS"] ?? "") { CanvasView.moveDelay = delay / 1000 }
        // SPRAWL_BENCHMARK_TIMING: a recording of real trackpad events (first column: time in ms), whose gaps are replayed.
        if let path = env["SPRAWL_BENCHMARK_TIMING"], let text = try? String(contentsOfFile: path, encoding: .utf8) {
            let times = text.split(separator: "\n").dropFirst().compactMap { Double($0.split(separator: ",").first ?? "") }
            timing = zip(times, times.dropFirst()).map { ($1 - $0) / 1000 }.filter { $0 < 0.05 }
        }

        // In front of other windows so macOS really handles it, but fully see-through, and it never takes the keyboard
        // or the mouse: the Mac can be used as usual meanwhile.
        window.level = .floating
        window.ignoresMouseEvents = true
        window.alphaValue = visible ? 0.01 : 0
        let screen = NSScreen.main!.visibleFrame
        window.setFrame(CGRect(x: screen.midX - 700, y: screen.midY - 475, width: 1400, height: 950), display: false)
        window.orderFrontRegardless()

        // A tiny Metal picture in the corner is handed over together with each frame. macOS says when it was
        // really shown, which tells whether the frame made it to the screen.
        marker.device = device
        marker.pixelFormat = .bgra8Unorm
        marker.presentsWithTransaction = true
        marker.drawableSize = CGSize(width: 2, height: 2)
        marker.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        canvas.layer?.addSublayer(marker)

        canvas.onFrame = { [weak self] link in self?.frame(link) }
        canvas.tiles.onPass = { [weak self] in self?.passes.append($0) }
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue,
                                                          true, 0) { [weak self] _, activity in
            guard let self else { return }
            let now = CACurrentMediaTime()
            if activity == .afterWaiting { busySince = now } else if let since = busySince { busy.append((since, now)); busySince = nil }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
    }

    // MARK: Test drawings

    private static func drawing(_ name: String) -> (items: [Item], page: Page?) {
        var random = Seeded(state: 42)
        func strokes(_ count: Int, points: Int, highlighters: Int = 0) -> [Item] {
            (0..<count).map { n in
                var p = CGPoint(x: .random(in: -3200...3200, using: &random), y: .random(in: -1200...1200, using: &random))
                var angle = Double.random(in: 0...6.3, using: &random)
                let line = (0..<points).map { _ in
                    angle += .random(in: -0.5...0.5, using: &random)
                    p = p + CGPoint(x: cos(angle) * 8, y: sin(angle) * 8)
                    return p
                }
                let kind: Stroke.Kind = n < highlighters ? .highlighter : .pen
                return Item(.stroke(Stroke(kind: kind, points: line, width: kind == .highlighter ? 20 : 3, color: .ink)))
            }
        }
        switch name {
        case "normal": return (strokes(1500, points: 40), nil)
        case "full": return (strokes(20000, points: 60, highlighters: 500), nil)
        case "page":
            let page = Page(width: 6400, height: 2400)
            return (strokes(1500, points: 40).map { item in
                guard case .stroke(var s) = item.content else { return item }
                s.points = s.points.map { $0 + CGPoint(x: 3200, y: 1200) }
                return Item(.stroke(s))
            }, page)
        default: return ([], nil)
        }
    }

    // MARK: Running

    private func next() {
        guard !runs.isEmpty else { finish(); return }
        let name = runs.removeFirst()
        let (items, page) = Benchmark.drawing(name)
        let document = Document(items: items)
        occupied = []
        for node in document.nodes {
            let b = node.bounds.insetBy(dx: -1, dy: -1), size = TileRenderer.tileSize
            for x in Int((b.minX / size).rounded(.down))...Int((b.maxX / size).rounded(.down)) {
                for y in Int((b.minY / size).rounded(.down))...Int((b.maxY / size).rounded(.down)) { occupied.insert([x, y]) }
            }
        }
        let view = canvas.bounds.size
        let center = page.map { CGPoint(x: $0.width / 2, y: $0.height / 2) } ?? .zero
        startOrigin = center - CGPoint(x: view.width / 2, y: view.height / 2)
        canvas.show(document, camera: Camera(origin: startOrigin, scale: 1), page: page)
        // Let the first tiles arrive, then move.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.move(name) }
    }

    /// Fast back and forth, mostly sideways: 1,200 points to each side once a second, up to 7,500 points per second.
    private static func position(_ t: Double) -> CGPoint {
        CGPoint(x: 1200 * sin(2 * .pi * t), y: 150 * sin(2 * .pi * t / 2.3))
    }

    private func move(_ name: String) {
        frames = []
        passes = []
        busy = []
        presentedLock.withLock { presentedTimes = [:] }
        lastPosition = .zero
        rest = .zero
        eventMs = []
        eventsSinceFrame = 0
        started = CACurrentMediaTime()
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        if timing.isEmpty {
            timer.schedule(deadline: .now(), repeating: 1 / eventRate, leeway: .nanoseconds(0))
            timer.setEventHandler { [weak self] in self?.scroll() }
        } else {
            // The gaps between real trackpad events, one after the other, as they were recorded.
            var due = started, next = 0
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                while due <= CACurrentMediaTime() {
                    scroll()
                    due += timing[next % timing.count]
                    next += 1
                }
                timer.schedule(deadline: DispatchTime(uptimeNanoseconds: UInt64(due * 1e9)), leeway: .nanoseconds(0))
            }
            timer.schedule(deadline: .now(), leeway: .nanoseconds(0))
        }
        driver = timer
        timer.resume()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            self.driver?.cancel()
            self.driver = nil
            // Wait for the screen to calm down, then measure how busy the app is while nothing happens.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let ended = CACurrentMediaTime()
                let cpuBefore = Benchmark.cpuTime(), wallBefore = CACurrentMediaTime()
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    let idle = (Benchmark.cpuTime() - cpuBefore) / (CACurrentMediaTime() - wallBefore) * 100
                    self.write(name, ended: ended, idleCPU: idle)
                    self.next()
                }
            }
        }
    }

    /// One trackpad event: moves by as much as the hand moved since the last one.
    private func scroll() {
        let p = Benchmark.position(CACurrentMediaTime() - started)
        var delta = p - lastPosition + rest
        lastPosition = p
        let whole = CGPoint(x: delta.x.rounded(.towardZero), y: delta.y.rounded(.towardZero))
        rest = delta - whole
        delta = whole
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                               wheel1: Int32(delta.y), wheel2: Int32(delta.x), wheel3: 0) else { return }
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.timestamp = UInt64(CACurrentMediaTime() * 1e9)      // as the trackpad would stamp it
        guard let event = NSEvent(cgEvent: cg) else { return }
        eventsSinceFrame += 1
        let begin = CACurrentMediaTime()
        canvas.scrollWheel(with: event)
        eventMs.append((CACurrentMediaTime() - begin) * 1000)
    }

    private func frame(_ link: CADisplayLink) {
        guard driver != nil else { return }
        let begin = CACurrentMediaTime()
        let index = frames.count
        let hand = Benchmark.position(link.targetTimestamp - started)
        let missing = canvas.tiles.missingAreas().filter {
            occupied.contains([Int(($0.minX / TileRenderer.tileSize).rounded()), Int(($0.minY / TileRenderer.tileSize).rounded())])
        }.count
        var frame = Frame(timestamp: link.timestamp, target: link.targetTimestamp, called: begin,
                          x: startOrigin.x - canvas.camera.origin.x, ideal: hand.x, events: eventsSinceFrame, missing: missing, probeMs: 0)
        eventsSinceFrame = 0
        if visible, let drawable = marker.nextDrawable(), let buffer = commands.makeCommandBuffer() {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = index % 2 == 0 ? MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0.02)
                                                                 : MTLClearColor(red: 1, green: 1, blue: 1, alpha: 0.02)
            buffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
            drawable.addPresentedHandler { [weak self] shown in
                self?.presentedLock.withLock { self?.presentedTimes[index] = shown.presentedTime }
            }
            buffer.commit()
            buffer.waitUntilScheduled()
            drawable.present()
        }
        frame.probeMs = (CACurrentMediaTime() - begin) * 1000
        frames.append(frame)
    }

    // MARK: Results

    private static func cpuTime() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    private func write(_ name: String, ended: CFTimeInterval, idleCPU: Double) {
        presentedLock.withLock { for (i, t) in presentedTimes where i < frames.count { frames[i].presented = t } }
        let period = 1 / Double(NSScreen.main?.maximumFramesPerSecond ?? 60)
        var csv = "frame,target_ms,late_ms,x,ideal_x,error_pt,events,missing_tiles,probe_ms,presented_ms,shown_after_target_ms\n"
        for (i, f) in frames.enumerated() {
            let shown = f.presented > 0 ? String(format: "%.2f", (f.presented - started) * 1000) : ""
            let after = f.presented > 0 ? String(format: "%.2f", (f.presented - f.target) * 1000) : ""
            csv += String(format: "%d,%.2f,%.2f,%.1f,%.1f,%.1f,%d,%d,%.2f,", i, (f.target - started) * 1000, (f.called - f.timestamp) * 1000,
                          f.x, f.ideal, f.x - f.ideal, f.events, f.missing, f.probeMs) + shown + "," + after + "\n"
        }
        try? csv.write(to: out.appending(path: "\(name).csv"), atomically: true, encoding: .utf8)

        // Frames of the screen during the movement, and how many of them showed a new picture.
        let moving = frames.filter { $0.target - started <= seconds }
        let span = (moving.last?.target ?? started) - (moving.first?.target ?? started)
        let vsyncs = Int((span / period).rounded()) + 1
        var skipped = 0
        for (a, b) in zip(moving, moving.dropFirst()) { skipped += max(0, Int(((b.target - a.target) / period).rounded()) - 1) }
        let shown = moving.map(\.presented).filter { $0 > 0 }
        var uniqueShown = Set<Int>()
        for t in shown { uniqueShown.insert(Int((t / period).rounded())) }
        var gaps: [Int: Int] = [:]
        let sortedShown = uniqueShown.sorted()
        for (a, b) in zip(sortedShown, sortedShown.dropFirst()) { gaps[b - a, default: 0] += 1 }
        let lateShown = moving.filter { $0.presented > 0 && $0.presented - $0.target > period * 0.5 }.count
        let still = zip(moving, moving.dropFirst()).filter { $0.x == $1.x && abs($1.ideal - $0.ideal) > 1 }.count
        // The hand changes its step from one frame to the next by at most 3.3 points here, so a step that differs
        // from the one before by more than 12 points shows as a jerk.
        let steps = zip(moving, moving.dropFirst()).map { $1.x - $0.x }
        let uneven = zip(steps, steps.dropFirst()).filter { abs($1 - $0) > 12 }.count
        let dropped = moving.filter { $0.presented == 0 }.count
        let long = busy.filter { $0.end - $0.start > 0.008 }.map { String(format: "%.0f ms at %.2f s", ($0.end - $0.start) * 1000, $0.start - started) }
        try? long.joined(separator: "\n").write(to: out.appending(path: "\(name)-hangs.txt"), atomically: true, encoding: .utf8)
        let errors = moving.map { abs($0.x - $0.ideal) }.sorted()
        let missingFrames = moving.filter { $0.missing > 0 }.count
        let window = (started, started + seconds)
        let spans = busy.filter { $0.start >= window.0 && $0.end <= window.1 }.map { ($0.end - $0.start) * 1000 }
        let late = moving.map { ($0.called - $0.timestamp) * 1000 }.sorted()
        let drawMs = passes.map { ($0.drawn - $0.prepared) * 1000 }.sorted()
        let prepareMs = passes.map { ($0.prepared - $0.start) * 1000 }.sorted()
        let waitMs = passes.map { ($0.placing - $0.drawn) * 1000 }.sorted()
        let placeMs = passes.map { ($0.placed - $0.placing) * 1000 }.sorted()
        func pct(_ v: [Double], _ p: Double) -> String { v.isEmpty ? "-" : String(format: "%.1f", v[min(v.count - 1, Int(Double(v.count) * p))]) }
        let lines = [
            "== \(name): \(canvas.document.nodes.count) objects, \(Int(1 / period)) Hz screen, events \(timing.isEmpty ? "\(Int(eventRate))/s" : "replayed"), window visible: \(self.window.occlusionState.contains(.visible))",
            "  screen frames during movement: \(vsyncs), frame callbacks: \(moving.count), callbacks skipped: \(skipped)",
            "  shown on screen: \(uniqueShown.count) of \(vsyncs) (\(String(format: "%.1f", Double(uniqueShown.count) / Double(max(vsyncs, 1)) * 100)) %), shown later than planned: \(lateShown)",
            "  gaps between shown frames (in screen frames): \(gaps.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: " "))",
            "  frames without new position while the hand moved: \(still), uneven steps: \(uneven), handed over but never shown: \(dropped)",
            "  position error (pt) median \(pct(errors.map(Double.init), 0.5)), p95 \(pct(errors.map(Double.init), 0.95)), max \(pct(errors.map(Double.init), 1))",
            "  frames with drawing missing on screen: \(missingFrames), most tiles missing at once: \(moving.map(\.missing).max() ?? 0)",
            "  main thread busy per frame: \(String(format: "%.2f", spans.reduce(0, +) / Double(max(moving.count, 1)))) ms; spans: \(spans.count), >8.3 ms: \(spans.filter { $0 > 8.33 }.count), >16.7 ms: \(spans.filter { $0 > 16.7 }.count), max \(pct(spans.sorted(), 1)) ms",
            "  frame callback late (ms) median \(pct(late, 0.5)), p95 \(pct(late, 0.95)), max \(pct(late, 1)); measuring itself p95 \(pct(moving.map(\.probeMs).sorted(), 0.95)) ms",
            "  tile passes: \(passes.count), tiles \(passes.map(\.tiles).reduce(0, +)); prepare on main p95 \(pct(prepareMs, 0.95)) max \(pct(prepareMs, 1)) ms; drawing p50 \(pct(drawMs, 0.5)) p95 \(pct(drawMs, 0.95)) max \(pct(drawMs, 1)) ms; waiting for main p95 \(pct(waitMs, 0.95)) max \(pct(waitMs, 1)) ms; placing on main p95 \(pct(placeMs, 0.95)) max \(pct(placeMs, 1)) ms",
            "  handling one trackpad event: first \(String(format: "%.1f", eventMs.first ?? 0)) ms, p95 \(pct(eventMs.sorted(), 0.95)) ms, max \(pct(eventMs.sorted(), 1)) ms",
            "  idle CPU afterwards: \(String(format: "%.2f", idleCPU)) %",
        ]
        _ = ended
        report += lines
        print(lines.joined(separator: "\n"))
        fflush(stdout)
    }

    private func finish() {
        try? report.joined(separator: "\n").appending("\n").write(to: out.appending(path: "summary.txt"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }
}

/// Always the same "random" drawing, so measurements can be compared.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
