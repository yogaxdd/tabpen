import Foundation
import Combine
import UIKit
import ImageIO

struct PenSample {
    var phase: Int      // 0 hover, 1 down, 2 move, 3 up, 4 cancel
    var x: Double       // 0...1
    var y: Double
    var p: Double       // pressure 0...1
    var tiltX: Double
    var tiltY: Double
    var btn: Int
}

struct DiscoveredHost: Identifiable, Equatable {
    var id: String { ip }
    let ip: String
    let port: Int
    let screen: String
    let name: String
}

/// Klien UDP TabPen: discovery PC di LAN + kirim sampel pencil biner.
/// Sengaja pakai BSD socket langsung, bukan Network framework, supaya
/// broadcast discovery dan kirim paket kecil bisa secepat mungkin.
final class PenClient: ObservableObject {
    @Published var discovered: [DiscoveredHost] = []
    @Published var connected = false
    @Published var connecting = false
    @Published var errorMessage: String?
    @Published var screenW = 1920
    @Published var screenH = 1080
    @Published var pingMs: Int?
    @Published var lastPressure: Double = 0
    @Published var eventsPerSec = 0
    @Published var transport = "Wi-Fi"   // "Wi-Fi" atau "USB"
    @Published var usbArmed = true
    @Published var activeApp = "" // exe aktif di PC, buat profil otomatis       // false sesudah user pencet Putus di mode USB

    var onUSBStreamFrame: ((UIImage) -> Void)?
    private let frameLock = NSLock()
    private var frameBusy = false

    static func decodeJPEG(_ data: Data, maxPixel: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cg)
    }
    private let usb = USBServer()

    private var fd: Int32 = -1
    private var hostIP = ""
    private var hostPort = 8787
    private var session: UInt32 = 0
    private var token = ""
    private var seq: UInt32 = 0
    private var pingSentAt = Date()
    private var lastPong = Date()
    private var sentCounter = 0
    private var lastPressurePublish = Date.distantPast
    private var timers: [Timer] = []
    private var started = false

    var streamW = 1600
    var streamQ = 70
    var streamFPS = 30

    var streamURL: URL? {
        guard connected, !token.isEmpty else { return nil }
        return URL(string: "http://\(hostIP):\(hostPort)/stream?k=\(token)&w=\(streamW)&q=\(streamQ)&fps=\(streamFPS)")
    }

    /// Shortcut keyboard ke PC. mods: bit0 Ctrl, bit1 Shift, bit2 Alt.
    /// action: 0 tap, 1 tahan, 2 lepas.
    func sendKey(mods: Int, vk: Int, action: Int = 0) {
        guard connected else { return }
        if transport == "USB" {
            var pkt: [UInt8] = [0x4B, UInt8(mods)] // 'K'
            pkt.appendLE(UInt16(vk))
            pkt.append(UInt8(action))
            usb.sendPen(payload: pkt)
        } else {
            var pkt: [UInt8] = [0x4B] // 'K'
            pkt.appendLE(session)
            pkt.append(UInt8(mods))
            pkt.appendLE(UInt16(vk))
            pkt.append(UInt8(action))
            send(pkt, ip: hostIP, port: hostPort)
        }
    }

    /// Scroll mouse ke PC. mods bit0 = Ctrl (zoom), bit1 = Shift.
    func sendWheel(mods: Int, dx: Int, dy: Int) {
        guard connected else { return }
        if transport == "USB" {
            var pkt: [UInt8] = [0x57, UInt8(mods)] // 'W'
            pkt.appendLE(UInt16(bitPattern: Int16(clamping: dx)))
            pkt.appendLE(UInt16(bitPattern: Int16(clamping: dy)))
            usb.sendPen(payload: pkt)
        } else {
            var pkt: [UInt8] = [0x57] // 'W'
            pkt.appendLE(session)
            pkt.append(UInt8(mods))
            pkt.appendLE(UInt16(bitPattern: Int16(clamping: dx)))
            pkt.appendLE(UInt16(bitPattern: Int16(clamping: dy)))
            send(pkt, ip: hostIP, port: hostPort)
        }
    }

    func sendStreamSettings() {
        guard transport == "USB", connected else { return }
        var pkt: [UInt8] = [0x53] // 'S'
        pkt.appendLE(UInt16(streamW))
        pkt.append(UInt8(streamQ))
        pkt.append(UInt8(streamFPS))
        usb.sendPen(payload: pkt)
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        usb.onPenFrame = { [weak self] pkt in self?.handleUSBFrame(pkt) }
        usb.onPenDisconnect = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.transport == "USB" else { return }
                self.connected = false
                self.pingMs = nil
            }
        }
        usb.onStreamFrame = { [weak self] jpeg in
            // Decode di background dan buang frame kalau yang sebelumnya
            // belum selesai ditampilkan. Frame yang numpuk di antrean
            // utama bikin memori meledak sampai iPad respring.
            guard let self else { return }
            self.frameLock.lock()
            if self.frameBusy {
                self.frameLock.unlock()
                return
            }
            self.frameBusy = true
            self.frameLock.unlock()
            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                let img = Self.decodeJPEG(jpeg, maxPixel: 1920)
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let img { self.onUSBStreamFrame?(img) }
                    self.frameLock.lock()
                    self.frameBusy = false
                    self.frameLock.unlock()
                }
            }
        }
        usb.start()
        openSocket()
        startReceiver()
        discover()
        let t1 = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.discover()
        }
        let t2 = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.tick()
        }
        timers = [t1, t2]
    }

    private func openSocket() {
        fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else {
            errorMessage = "Gagal membuka socket UDP."
            return
        }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    private func startReceiver() {
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            guard let self else { return }
            var buf = [UInt8](repeating: 0, count: 4096)
            while self.fd >= 0 {
                var src = sockaddr_in()
                var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &src) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        recvfrom(self.fd, &buf, buf.count, 0, sa, &len)
                    }
                }
                if n > 0 {
                    var addr = src.sin_addr
                    let ip = String(cString: inet_ntoa(addr))
                    self.handle(Array(buf[0..<n]), fromIP: ip)
                }
            }
        }
    }

    private func tick() {
        eventsPerSec = sentCounter
        sentCounter = 0
        guard connected else { return }
        if Date().timeIntervalSince(lastPong) > 4.5 {
            disconnect(reason: "Koneksi ke PC putus (tidak ada balasan). Cek TabPen.exe masih jalan dan Wi-Fi sama.")
            return
        }
        pingSentAt = Date()
        if transport == "USB" {
            var pkt: [UInt8] = [0x49] // 'I'
            pkt.appendLE(UInt64(Date().timeIntervalSince1970 * 1000))
            usb.sendPen(payload: pkt)
        } else {
            var pkt: [UInt8] = [0x49] // 'I'
            pkt.appendLE(session)
            pkt.appendLE(UInt64(Date().timeIntervalSince1970 * 1000))
            send(pkt, ip: hostIP, port: hostPort)
        }
    }

    // MARK: - Discovery & connect

    func discover() {
        send(Array("TABPEN?".utf8), ip: "255.255.255.255", port: 8788)
    }

    func connect(ip: String, port: Int, pin: String) {
        hostIP = ip
        hostPort = port
        connecting = true
        errorMessage = nil
        send(Array("H\(pin)".utf8), ip: ip, port: port)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.connecting, !self.connected else { return }
            self.connecting = false
            self.errorMessage = "PC tidak menjawab. Pastikan TabPen.exe jalan, Wi-Fi sama, dan firewall di-Allow."
        }
    }

    func armUSB() { usbArmed = true }

    func disconnect(reason: String? = nil) {
        if transport == "USB" {
            usbArmed = false
            usb.closePen()
            connected = false
            pingMs = nil
            if let reason { errorMessage = reason }
            return
        }
        if connected {
            var pkt: [UInt8] = [0x42] // 'B'
            pkt.appendLE(session)
            send(pkt, ip: hostIP, port: hostPort)
        }
        connected = false
        connecting = false
        session = 0
        token = ""
        pingMs = nil
        if let reason { errorMessage = reason }
    }

    // MARK: - Pen

    func sendMode(cintiq: Bool) {
        guard transport == "USB", connected else { return }
        usb.sendPen(payload: [0x4D, cintiq ? 1 : 0]) // 'M'
    }

    func send(samples: [PenSample]) {
        guard connected, !samples.isEmpty else { return }
        var pkt: [UInt8] = [0x50] // 'P'
        if transport != "USB" {
            seq &+= 1
            pkt.appendLE(session)
            pkt.appendLE(seq)
        }
        pkt.append(UInt8(min(samples.count, 255)))
        for s in samples.prefix(255) {
            pkt.append(UInt8(s.phase))
            pkt.appendLE(UInt16(clamp01(s.x) * 65535))
            pkt.appendLE(UInt16(clamp01(s.y) * 65535))
            pkt.appendLE(UInt16(clamp01(s.p) * 65535))
            pkt.append(UInt8(bitPattern: Int8(clamp(s.tiltX, -90, 90))))
            pkt.append(UInt8(bitPattern: Int8(clamp(s.tiltY, -90, 90))))
            pkt.append(UInt8(s.btn))
        }
        if transport == "USB" {
            usb.sendPen(payload: pkt)
        } else {
            send(pkt, ip: hostIP, port: hostPort)
        }
        sentCounter += samples.count
        if Date().timeIntervalSince(lastPressurePublish) > 0.25 {
            lastPressurePublish = Date()
            lastPressure = samples.last?.p ?? 0
        }
    }

    // MARK: - Packet handling

    private func handle(_ pkt: [UInt8], fromIP ip: String) {
        guard let kind = pkt.first else { return }
        switch kind {
        case 0x54: // 'T' discovery beacon TABPEN1|port|WxH|name
            let text = String(bytes: pkt, encoding: .utf8) ?? ""
            let parts = text.split(separator: "|", maxSplits: 3).map(String.init)
            guard parts.count == 4, parts[0] == "TABPEN1", let port = Int(parts[1]) else { return }
            let host = DiscoveredHost(ip: ip, port: port, screen: parts[2], name: parts[3])
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let i = self.discovered.firstIndex(where: { $0.ip == ip }) {
                    if self.discovered[i] != host { self.discovered[i] = host }
                } else {
                    self.discovered.append(host)
                }
            }
        case 0x57: // 'W' welcome
            guard pkt.count >= 10 else { return }
            let sess = pkt.readLE32(at: 1)
            let w = Int(pkt.readLE16(at: 5))
            let h = Int(pkt.readLE16(at: 7))
            let tokLen = Int(pkt[9])
            let tok = pkt.count >= 10 + tokLen
                ? String(bytes: pkt[10..<(10 + tokLen)], encoding: .utf8) ?? "" : ""
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.session = sess
                self.screenW = w
                self.screenH = h
                self.token = tok
                self.transport = "Wi-Fi"
                self.connected = true
                self.connecting = false
                self.errorMessage = nil
                self.lastPong = Date()
            }
        case 0x58: // 'X' PIN salah
            DispatchQueue.main.async { [weak self] in
                self?.connecting = false
                self?.errorMessage = "PIN salah. Lihat PIN 4 digit di jendela TabPen di PC."
            }
        case 0x41: // 'A' aplikasi aktif di PC
            let app = String(bytes: pkt.dropFirst(), encoding: .utf8) ?? ""
            DispatchQueue.main.async { [weak self] in self?.activeApp = app }
        case 0x4F: // 'O' pong
            let ms = Int(Date().timeIntervalSince(pingSentAt) * 1000)
            DispatchQueue.main.async { [weak self] in
                self?.pingMs = max(0, ms)
                self?.lastPong = Date()
            }
        default:
            break
        }
    }

    // MARK: - USB frames

    private func handleUSBFrame(_ pkt: [UInt8]) {
        guard let kind = pkt.first else { return }
        switch kind {
        case 0x57: // 'W' welcome dari host lewat kabel
            guard pkt.count >= 5 else { return }
            let w = Int(pkt.readLE16(at: 1))
            let h = Int(pkt.readLE16(at: 3))
            DispatchQueue.main.async { [weak self] in
                guard let self, self.usbArmed else {
                    self?.usb.closePen()
                    return
                }
                self.screenW = w
                self.screenH = h
                self.transport = "USB"
                self.connected = true
                self.connecting = false
                self.errorMessage = nil
                self.lastPong = Date()
            }
        case 0x41: // 'A' aplikasi aktif di PC
            let app = String(bytes: pkt.dropFirst(), encoding: .utf8) ?? ""
            DispatchQueue.main.async { [weak self] in self?.activeApp = app }
        case 0x4F: // 'O' pong
            let ms = Int(Date().timeIntervalSince(pingSentAt) * 1000)
            DispatchQueue.main.async { [weak self] in
                self?.pingMs = max(0, ms)
                self?.lastPong = Date()
            }
        default:
            break
        }
    }

    // MARK: - Low level send

    private func send(_ data: [UInt8], ip: String, port: Int) {
        guard fd >= 0 else { return }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port)).bigEndian
        addr.sin_addr.s_addr = inet_addr(ip)
        _ = data.withUnsafeBufferPointer { bp in
            withUnsafePointer(to: &addr) { ap in
                ap.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(fd, bp.baseAddress, data.count, 0, sa,
                           socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }
}

private func clamp01(_ v: Double) -> Double { min(1, max(0, v)) }
private func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, v)) }

private extension Array where Element == UInt8 {
    mutating func appendLE(_ v: UInt16) {
        append(UInt8(v & 0xFF)); append(UInt8(v >> 8))
    }
    mutating func appendLE(_ v: UInt32) {
        for i in 0..<4 { append(UInt8((v >> (8 * i)) & 0xFF)) }
    }
    mutating func appendLE(_ v: UInt64) {
        for i in 0..<8 { append(UInt8((v >> (8 * i)) & 0xFF)) }
    }
    func readLE16(at i: Int) -> UInt16 {
        UInt16(self[i]) | (UInt16(self[i + 1]) << 8)
    }
    func readLE32(at i: Int) -> UInt32 {
        UInt32(self[i]) | (UInt32(self[i + 1]) << 8) |
        (UInt32(self[i + 2]) << 16) | (UInt32(self[i + 3]) << 24)
    }
}
