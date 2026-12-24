import SwiftUI
import UIKit

enum DrawMode: String, CaseIterable {
    case intuos = "Intuos"
    case cintiq = "Cintiq"
}

struct CanvasView: UIViewRepresentable {
    @ObservedObject var client: PenClient
    var mode: DrawMode
    var geser: Bool
    var fakePressure: Bool
    var smoothing: Double = 0.25
    var pressureGamma: Double = 1.0
    var rotate180: Bool = false
    var instantTrail: Bool = true
    var precision: Bool = false
    var offsetX: Double = 0
    var offsetY: Double = 0
    var areaPercent: Double = 100

    func makeUIView(context: Context) -> PenCanvasView {
        let v = PenCanvasView()
        v.client = client
        return v
    }

    func updateUIView(_ v: PenCanvasView, context: Context) {
        v.client = client
        v.mode = mode
        v.geser = geser
        v.fakePressure = fakePressure
        v.smoothing = smoothing
        v.pressureGamma = pressureGamma
        v.rotate180 = rotate180
        v.instantTrail = instantTrail
        v.precision = precision
        v.offsetX = offsetX
        v.offsetY = offsetY
        v.areaPercent = areaPercent
        v.refreshStream()
    }
}

/// Area gambar: tangkap pencil mentah dari iOS (coalesced touches),
/// jari dipakai geser kursor tanpa klik (pengganti hover).
final class PenCanvasView: UIView, URLSessionDataDelegate, UIGestureRecognizerDelegate {
    var client: PenClient?
    var mode: DrawMode = .intuos { didSet { if oldValue != mode { setNeedsDisplay(); refreshStream() } } }
    var geser = false
    var fakePressure = false
    var smoothing: Double = 0.25
    var pressureGamma: Double = 1.0
    var rotate180 = false { didSet { applyRotation() } }
    var instantTrail = true
    var precision = false { didSet { setNeedsDisplay() } }
    var offsetX: Double = 0
    var offsetY: Double = 0
    var areaPercent: Double = 100

    /// Transform mapping ala driver Wacom/XP-Pen: area aktif Intuos,
    /// precision mode (area diperkecil di tengah), kalibrasi offset.
    private func applyMapping(_ x0: Double, _ y0: Double) -> (Double, Double) {
        var x = x0, y = y0
        if mode == .intuos {
            let area = min(1, max(0.5, areaPercent / 100))
            x = (x - (1 - area) / 2) / area
            y = (y - (1 - area) / 2) / area
        }
        if precision {
            x = 0.5 + (x - 0.5) * 0.45
            y = 0.5 + (y - 0.5) * 0.45
        }
        x += offsetX / Double(max(1, client?.screenW ?? 1920))
        y += offsetY / Double(max(1, client?.screenH ?? 1080))
        return (x, y)
    }

    private let trailView = TrailView()
    private var smoothX: Double?
    private var smoothY: Double?
    private var lastTrailPoint: CGPoint?
    private var gestureStart: TimeInterval = 0
    private var gestureMaxFingers = 0
    private var gestureActiveFingers = 0

    private let imageView = UIImageView()
    private var streamTask: URLSessionDataTask?
    private var streamURLString = ""
    private var streamBuffer = Data()
    private var latestJPEG: Data?
    private var decodingFrame = false
    private lazy var streamSession = URLSession(
        configuration: .default, delegate: self, delegateQueue: nil)

    private var pencilTouch: UITouch?
    private var fingerTouch: UITouch?
    private var fingerStartTime: TimeInterval = 0
    private var fingerStartPoint: CGPoint = .zero

    private var fakeP: Double = 0.35
    private var lastMovePoint: CGPoint?
    private var lastMoveTime: TimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1)
        isMultipleTouchEnabled = true
        imageView.contentMode = .scaleToFill
        imageView.isHidden = true
        imageView.backgroundColor = .black
        addSubview(imageView)
        // Cubit dua jari = zoom, geser dua jari = pan canvas.
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerPan(_:)))
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        pan.delegate = self
        addGestureRecognizer(pan)
        trailView.isUserInteractionEnabled = false
        trailView.backgroundColor = .clear
        addSubview(trailView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) tidak dipakai") }

    // MARK: - Geometry

    private var frameRect: CGRect {
        let sw = CGFloat(client?.screenW ?? 1920)
        let sh = CGFloat(client?.screenH ?? 1080)
        let margin: CGFloat = 12
        let availW = bounds.width - margin * 2
        let availH = bounds.height - margin * 2
        guard availW > 0, availH > 0 else { return .zero }
        let aspect = sw / sh
        var w = availW
        var h = w / aspect
        if h > availH { h = availH; w = h * aspect }
        return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2,
                      width: w, height: h)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = frameRect
        trailView.frame = bounds
        setNeedsDisplay()
    }

    private func applyRotation() {
        imageView.transform = rotate180 ? CGAffineTransform(rotationAngle: .pi) : .identity
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let fr = frameRect
        ctx.setFillColor(UIColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1).cgColor)
        ctx.fill(fr)
        if mode == .intuos {
            ctx.setStrokeColor(UIColor(white: 1, alpha: 0.07).cgColor)
            ctx.setLineWidth(1)
            var x = fr.minX
            while x <= fr.maxX {
                ctx.move(to: CGPoint(x: x, y: fr.minY))
                ctx.addLine(to: CGPoint(x: x, y: fr.maxY))
                x += 48
            }
            var y = fr.minY
            while y <= fr.maxY {
                ctx.move(to: CGPoint(x: fr.minX, y: y))
                ctx.addLine(to: CGPoint(x: fr.maxX, y: y))
                y += 48
            }
            ctx.strokePath()
        }
        ctx.setStrokeColor(UIColor(white: 1, alpha: 0.35).cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(fr)
    }

    // MARK: - Stream (mode Cintiq, MJPEG)

    private var lastStreamKey = ""

    func refreshStream() {
        // Dipanggil tiap SwiftUI update (HUD berubah terus). Hanya setup
        // ulang kalau transport/mode beneran berubah, kalau tidak gambar
        // layar dikosongkan berulang dan kelihatan kedip-kedip.
        if client?.transport == "USB" {
            let key = "usb-\(mode.rawValue)"
            guard key != lastStreamKey else { return }
            lastStreamKey = key
            streamTask?.cancel()
            streamTask = nil
            streamURLString = ""
            imageView.isHidden = mode != .cintiq
            client?.onUSBStreamFrame = { [weak self] img in
                self?.imageView.image = img
            }
            client?.sendMode(cintiq: mode == .cintiq)
            return
        }
        lastStreamKey = ""
        guard mode == .cintiq, let url = client?.streamURL else {
            stopStream()
            return
        }
        if streamURLString == url.absoluteString, streamTask != nil { return }
        stopStream()
        streamURLString = url.absoluteString
        imageView.isHidden = false
        streamBuffer.removeAll()
        let task = streamSession.dataTask(with: url)
        streamTask = task
        task.resume()
    }

    private func stopStream() {
        streamTask?.cancel()
        streamTask = nil
        streamURLString = ""
        imageView.isHidden = true
        imageView.image = nil
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        streamBuffer.append(data)
        if streamBuffer.count > 4_000_000 { streamBuffer.removeAll() }
        let soi = Data([0xFF, 0xD8])
        let eoi = Data([0xFF, 0xD9])
        while let start = streamBuffer.range(of: soi),
              let end = streamBuffer.range(of: eoi, in: start.upperBound..<streamBuffer.count) {
            latestJPEG = streamBuffer.subdata(in: start.lowerBound..<end.upperBound)
            streamBuffer.removeSubrange(0..<end.upperBound)
        }
        // Hanya frame terakhir yang didecode, di background. Frame lama
        // dibuang, bukan ditumpuk sampai memori iPad habis.
        if let jpeg = latestJPEG, !decodingFrame {
            decodingFrame = true
            latestJPEG = nil
            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                let img = PenClient.decodeJPEG(jpeg, maxPixel: 1920)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.decodingFrame = false
                    if let img { self.imageView.image = img }
                }
            }
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    // MARK: - Gesture zoom & pan

    private var pinchAccum: CGFloat = 1
    private var lastPinchScale: CGFloat = 1
    private var lastPanTranslation: CGPoint = .zero
    private var pinchActive = false

    private func sendHover(at point: CGPoint) {
        let fr = frameRect
        guard fr.width > 0, fr.height > 0 else { return }
        var x = Double((point.x - fr.minX) / fr.width)
        var y = Double((point.y - fr.minY) / fr.height)
        if rotate180 { x = 1 - x; y = 1 - y }
        (x, y) = applyMapping(x, y)
        client?.send(samples: [PenSample(phase: 0,
                                         x: min(1, max(0, x)), y: min(1, max(0, y)),
                                         p: 0, tiltX: 0, tiltY: 0, btn: 0)])
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            pinchActive = true
            pinchAccum = 1
            lastPinchScale = 1
            sendHover(at: g.location(in: self))
        case .changed:
            pinchAccum *= g.scale / lastPinchScale
            lastPinchScale = g.scale
            while pinchAccum > 1.07 {
                client?.sendWheel(mods: 1, dx: 0, dy: 120) // Ctrl+scroll atas = zoom in
                pinchAccum /= 1.07
            }
            while pinchAccum < 0.93 {
                client?.sendWheel(mods: 1, dx: 0, dy: -120)
                pinchAccum /= 0.93
            }
        case .ended, .cancelled, .failed:
            pinchActive = false
        default:
            break
        }
    }

    @objc private func handleTwoFingerPan(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            lastPanTranslation = .zero
            sendHover(at: g.location(in: self))
        case .changed:
            let t = g.translation(in: self)
            let dx = t.x - lastPanTranslation.x
            let dy = t.y - lastPanTranslation.y
            lastPanTranslation = t
            // Saat lagi cubit, pan diabaikan biar zoom-nya tidak goyang.
            guard !pinchActive else { return }
            // Konten mengikuti jari, seperti trackpad.
            client?.sendWheel(mods: 0, dx: Int(-dx * 3), dy: Int(dy * 3))
        default:
            break
        }
    }

    // MARK: - Touch / pencil

    private func sample(_ touch: UITouch, phase: Int) -> PenSample {
        let loc = touch.location(in: self)
        let fr = frameRect
        var x = fr.width > 0 ? Double((loc.x - fr.minX) / fr.width) : 0
        var y = fr.height > 0 ? Double((loc.y - fr.minY) / fr.height) : 0
        if rotate180 { x = 1 - x; y = 1 - y }
        (x, y) = applyMapping(x, y)
        if touch.type == .pencil, phase == 1 || phase == 2 {
            // Smoothing garis: campur posisi baru dengan posisi sebelumnya.
            if phase == 1 || smoothX == nil {
                smoothX = x; smoothY = y
            } else {
                let k = 1 - min(0.85, max(0, smoothing))
                smoothX = (smoothX ?? x) + (x - (smoothX ?? x)) * k
                smoothY = (smoothY ?? y) + (y - (smoothY ?? y)) * k
            }
            x = smoothX ?? x
            y = smoothY ?? y
        }

        var p: Double = 0
        if phase == 1 || phase == 2 {
            if fakePressure {
                let now = touch.timestamp
                if phase == 1 || lastMovePoint == nil {
                    fakeP = 0.35
                } else if let last = lastMovePoint {
                    let dt = max(0.001, now - lastMoveTime)
                    let dist = hypot(loc.x - last.x, loc.y - last.y)
                    let speed = Double(dist) / dt / 1000 // px per ms
                    let target = min(1, max(0.15, 1.05 - speed * 0.55))
                    fakeP += (target - fakeP) * 0.35
                }
                lastMovePoint = loc
                lastMoveTime = now
                p = fakeP
            } else if touch.maximumPossibleForce > 0 {
                p = Double(touch.force / touch.maximumPossibleForce)
                if p <= 0 { p = 0.5 }
            } else {
                p = 0.5
            }
        }

        let altitude = Double(touch.altitudeAngle)
        let azimuth = Double(touch.azimuthAngle(in: self))
        let mag = (Double.pi / 2 - altitude) * 180 / Double.pi
        if p > 0 { p = pow(p, pressureGamma) }
        return PenSample(
            phase: phase,
            x: min(1, max(0, x)), y: min(1, max(0, y)), p: min(1, p),
            tiltX: sin(azimuth) * mag, tiltY: -cos(azimuth) * mag, btn: 0)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if touch.type == .pencil {
                guard pencilTouch == nil else { continue }
                pencilTouch = touch
                lastTrailPoint = touch.location(in: self)
                client?.send(samples: [sample(touch, phase: geser ? 0 : 1)])
            } else if touch.majorRadius < 45 {
                if gestureActiveFingers == 0 {
                    gestureStart = touch.timestamp
                    gestureMaxFingers = 0
                }
                gestureActiveFingers += 1
                gestureMaxFingers = max(gestureMaxFingers, gestureActiveFingers)
                guard pencilTouch == nil, fingerTouch == nil else { continue }
                // Jari = geser kursor tanpa klik (pengganti hover).
                fingerTouch = touch
                fingerStartTime = touch.timestamp
                fingerStartPoint = touch.location(in: self)
                client?.send(samples: [sample(touch, phase: 0)])
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if touch === pencilTouch {
                let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
                let samples = coalesced.map { sample($0, phase: geser ? 0 : 2) }
                client?.send(samples: samples)
                if instantTrail, mode == .cintiq, !geser, let last = lastTrailPoint {
                    let loc = touch.location(in: self)
                    let p = samples.last?.p ?? 0.5
                    trailView.addSegment(from: last, to: loc, width: 1 + CGFloat(p) * 4)
                    lastTrailPoint = loc
                }
            } else if touch === fingerTouch {
                client?.send(samples: [sample(touch, phase: 0)])
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if touch === pencilTouch {
                if !geser { client?.send(samples: [sample(touch, phase: 3)]) }
                pencilTouch = nil
                lastMovePoint = nil
                smoothX = nil; smoothY = nil
                lastTrailPoint = nil
                trailView.clearAfter(delay: 0.22)
            } else if touch.type != .pencil {
                gestureActiveFingers = max(0, gestureActiveFingers - 1)
                if touch === fingerTouch {
                    // Tap jari cepat tanpa geser = klik (bukan gesture 2/3 jari).
                    let loc = touch.location(in: self)
                    let quick = touch.timestamp - fingerStartTime < 0.28 &&
                        hypot(loc.x - fingerStartPoint.x, loc.y - fingerStartPoint.y) < 12
                    if quick, gestureMaxFingers < 2 {
                        client?.send(samples: [sample(touch, phase: 1), sample(touch, phase: 3)])
                    }
                    fingerTouch = nil
                }
                // Gesture animator: tap 2 jari = undo, tap 3 jari = redo.
                if gestureActiveFingers == 0, touch.timestamp - gestureStart < 0.4 {
                    if gestureMaxFingers == 2 {
                        client?.sendKey(mods: 1, vk: 0x5A) // Ctrl+Z
                    } else if gestureMaxFingers >= 3 {
                        client?.sendKey(mods: 3, vk: 0x5A) // Ctrl+Shift+Z
                    }
                    gestureMaxFingers = 0
                }
            }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if touch === pencilTouch {
                if !geser { client?.send(samples: [sample(touch, phase: 4)]) }
                pencilTouch = nil
                lastMovePoint = nil
            } else if touch === fingerTouch {
                fingerTouch = nil
            }
        }
    }
}


/// Jejak garis lokal yang muncul seketika di ujung pencil, biar delay
/// stream tidak terasa. Warna abu netral, hilang sendiri sesudah stroke.
final class TrailView: UIView {
    private var segments: [(from: CGPoint, to: CGPoint, width: CGFloat)] = []
    private var clearWork: DispatchWorkItem?

    func addSegment(from: CGPoint, to: CGPoint, width: CGFloat) {
        clearWork?.cancel()
        segments.append((from, to, width))
        if segments.count > 240 { segments.removeFirst(segments.count - 240) }
        // Gambar ulang hanya area segmen baru, bukan seluruh layar.
        let dirty = CGRect(x: min(from.x, to.x), y: min(from.y, to.y),
                           width: abs(to.x - from.x), height: abs(to.y - from.y))
            .insetBy(dx: -12, dy: -12)
        setNeedsDisplay(dirty)
    }

    func clearAfter(delay: TimeInterval) {
        clearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.segments.removeAll()
            self?.setNeedsDisplay()
        }
        clearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setStrokeColor(UIColor(white: 0.25, alpha: 0.75).cgColor)
        ctx.setLineCap(.round)
        for seg in segments {
            ctx.setLineWidth(seg.width)
            ctx.move(to: seg.from)
            ctx.addLine(to: seg.to)
            ctx.strokePath()
        }
    }
}
