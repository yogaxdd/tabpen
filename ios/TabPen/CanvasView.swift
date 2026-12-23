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
        v.refreshStream()
    }
}

/// Area gambar: tangkap pencil mentah dari iOS (coalesced touches),
/// jari dipakai geser kursor tanpa klik (pengganti hover).
final class PenCanvasView: UIView, URLSessionDataDelegate {
    var client: PenClient?
    var mode: DrawMode = .intuos { didSet { if oldValue != mode { setNeedsDisplay(); refreshStream() } } }
    var geser = false
    var fakePressure = false

    private let imageView = UIImageView()
    private var streamTask: URLSessionDataTask?
    private var streamURLString = ""
    private var streamBuffer = Data()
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
        setNeedsDisplay()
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

    func refreshStream() {
        if client?.transport == "USB" {
            stopStream()
            imageView.isHidden = mode != .cintiq
            client?.onUSBStreamFrame = { [weak self] img in
                self?.imageView.image = img
            }
            client?.sendMode(cintiq: mode == .cintiq)
            return
        }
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
            let jpeg = streamBuffer.subdata(in: start.lowerBound..<end.upperBound)
            streamBuffer.removeSubrange(0..<end.upperBound)
            if let img = UIImage(data: jpeg) {
                DispatchQueue.main.async { [weak self] in
                    self?.imageView.image = img
                }
            }
        }
    }

    // MARK: - Touch / pencil

    private func sample(_ touch: UITouch, phase: Int) -> PenSample {
        let loc = touch.location(in: self)
        let fr = frameRect
        let x = fr.width > 0 ? Double((loc.x - fr.minX) / fr.width) : 0
        let y = fr.height > 0 ? Double((loc.y - fr.minY) / fr.height) : 0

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
        return PenSample(
            phase: phase,
            x: min(1, max(0, x)), y: min(1, max(0, y)), p: p,
            tiltX: sin(azimuth) * mag, tiltY: -cos(azimuth) * mag, btn: 0)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if touch.type == .pencil {
                guard pencilTouch == nil else { continue }
                pencilTouch = touch
                client?.send(samples: [sample(touch, phase: geser ? 0 : 1)])
            } else if pencilTouch == nil, fingerTouch == nil, touch.majorRadius < 45 {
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
            } else if touch === fingerTouch {
                // Tap jari cepat tanpa geser = klik.
                let loc = touch.location(in: self)
                let quick = touch.timestamp - fingerStartTime < 0.28 &&
                    hypot(loc.x - fingerStartPoint.x, loc.y - fingerStartPoint.y) < 12
                if quick {
                    client?.send(samples: [sample(touch, phase: 1), sample(touch, phase: 3)])
                }
                fingerTouch = nil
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
