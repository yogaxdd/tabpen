import Foundation

/// Server TCP loopback di iPad buat jalur USB.
/// PC nyambung ke sini lewat tunnel usbmux (kabel), bukan lewat Wi-Fi:
///   port 18789: kontrol + pencil, frame [len u16][payload]
///   port 18790: stream layar,    frame [len u32][jpeg]
/// Bind hanya 127.0.0.1, jadi tidak terekspos ke jaringan Wi-Fi.
final class USBServer {
    var onPenFrame: (([UInt8]) -> Void)?
    var onPenDisconnect: (() -> Void)?
    var onStreamFrame: ((Data) -> Void)?

    private var penListenFD: Int32 = -1
    private var streamListenFD: Int32 = -1
    private var penFD: Int32 = -1
    private let lock = NSLock()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        penListenFD = makeListener(port: 18789)
        streamListenFD = makeListener(port: 18790)
        if penListenFD >= 0 { acceptLoop(listenFD: penListenFD, isPen: true) }
        if streamListenFD >= 0 { acceptLoop(listenFD: streamListenFD, isPen: false) }
    }

    func sendPen(payload: [UInt8]) {
        lock.lock()
        let fd = penFD
        lock.unlock()
        guard fd >= 0 else { return }
        var frame: [UInt8] = [UInt8(payload.count & 0xFF), UInt8(payload.count >> 8)]
        frame.append(contentsOf: payload)
        sendAll(fd: fd, data: frame)
    }

    func closePen() {
        lock.lock()
        let fd = penFD
        penFD = -1
        lock.unlock()
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
    }

    // MARK: - Socket plumbing

    private func makeListener(port: Int) -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port)).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) { ap in
            ap.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 1) == 0 else {
            close(fd)
            return -1
        }
        return fd
    }

    private func acceptLoop(listenFD: Int32, isPen: Bool) {
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            guard let self else { return }
            while true {
                let c = accept(listenFD, nil, nil)
                if c < 0 {
                    Thread.sleep(forTimeInterval: 0.5)
                    continue
                }
                var yes: Int32 = 1
                setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
                setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
                if isPen {
                    self.lock.lock()
                    self.penFD = c
                    self.lock.unlock()
                    self.readPenLoop(fd: c)
                } else {
                    self.readStreamLoop(fd: c)
                }
            }
        }
    }

    private func readPenLoop(fd: Int32) {
        while let hdr = readExact(fd: fd, count: 2) {
            let len = Int(hdr[0]) | (Int(hdr[1]) << 8)
            guard len > 0, len <= 8192, let payload = readExact(fd: fd, count: len) else { break }
            onPenFrame?(payload)
        }
        lock.lock()
        if penFD == fd { penFD = -1 }
        lock.unlock()
        close(fd)
        onPenDisconnect?()
    }

    private func readStreamLoop(fd: Int32) {
        while let hdr = readExact(fd: fd, count: 4) {
            let len = Int(hdr[0]) | (Int(hdr[1]) << 8) | (Int(hdr[2]) << 16) | (Int(hdr[3]) << 24)
            guard len > 0, len <= 4_000_000, let jpeg = readExact(fd: fd, count: len) else { break }
            onStreamFrame?(Data(jpeg))
        }
        close(fd)
    }

    private func readExact(fd: Int32, count: Int) -> [UInt8]? {
        var out: [UInt8] = []
        out.reserveCapacity(count)
        while out.count < count {
            var buf = [UInt8](repeating: 0, count: count - out.count)
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { return nil }
            out.append(contentsOf: buf[0..<n])
        }
        return out
    }

    private func sendAll(fd: Int32, data: [UInt8]) {
        var sent = 0
        while sent < data.count {
            let n = data.withUnsafeBufferPointer { bp -> Int in
                guard let base = bp.baseAddress else { return -1 }
                return send(fd, base + sent, data.count - sent, 0)
            }
            if n <= 0 { return }
            sent += n
        }
    }
}
