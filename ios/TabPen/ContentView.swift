import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var client = PenClient()
    @AppStorage("tabpen.pin") private var pin = ""
    @AppStorage("tabpen.manualIP") private var manualIP = ""
    @State private var selectedIP = ""
    @State private var mode: DrawMode = .intuos
    @State private var geser = false
    @State private var fakePressure = false
    @State private var connMode = "USB"
    @State private var showSettings = false
    @State private var activeTool = "brush"
    @AppStorage("tabpen.streamW") private var streamW = 1600
    @AppStorage("tabpen.streamQ") private var streamQ = 70
    @AppStorage("tabpen.streamFPS") private var streamFPS = 30
    @AppStorage("tabpen.smoothing") private var smoothing = 0.25
    @AppStorage("tabpen.gamma") private var gamma = 1.0
    @AppStorage("tabpen.instantTrail") private var instantTrail = true
    @AppStorage("tabpen.rotate180") private var rotate180 = false
    @AppStorage("tabpen.shortcutSide") private var shortcutSide = "kiri"
    @AppStorage("tabpen.shortcutVisible") private var shortcutVisible = true
    @AppStorage("tabpen.layoutProfile") private var layoutProfile = "gambar"
    @AppStorage("tabpen.autoProfile") private var autoProfile = true
    @AppStorage("tabpen.offsetX") private var offsetX = 0.0
    @AppStorage("tabpen.offsetY") private var offsetY = 0.0
    @AppStorage("tabpen.areaPercent") private var areaPercent = 100.0
    @State private var precision = false
    @State private var showRadial = false
    @State private var dialZoom = false

    var body: some View {
        ZStack {
            Color(red: 0.04, green: 0.04, blue: 0.05).ignoresSafeArea()
            if client.connected {
                canvasScreen
            } else {
                connectScreen
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            applyStreamSettings()
            client.start()
        }
        .sheet(isPresented: $showSettings) { settingsSheet }
        .onChange(of: client.activeApp) { _, app in
            guard autoProfile else { return }
            if app.contains("affinity") || app.contains("illustrator")
                || app.contains("inkscape") || app.contains("corel") {
                layoutProfile = "vektor"
            } else if app.contains("krita") || app.contains("photoshop")
                        || app.contains("clipstudio") || app.contains("sai") {
                layoutProfile = "gambar"
            } else if app.contains("blender") {
                layoutProfile = "umum"
            }
        }
    }

    // MARK: - Layar koneksi

    private var connectScreen: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("TabPen")
                        .font(.system(size: 34, weight: .bold))
                    Text("iPad jadi drawing tablet buat PC. Mode Intuos dan Cintiq.")
                        .foregroundStyle(.secondary)
                }

                Picker("Koneksi", selection: $connMode) {
                    Text("USB (kabel, paling smooth)").tag("USB")
                    Text("Wi-Fi").tag("Wi-Fi")
                }
                .pickerStyle(.segmented)

                if connMode == "USB" {
                    usbPanel
                }

                if connMode == "Wi-Fi" {
                GroupBox("PC ditemukan di Wi-Fi ini") {
                    VStack(alignment: .leading, spacing: 10) {
                        if client.discovered.isEmpty {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("Mencari PC… pastikan TabPen.exe jalan di PC dan Wi-Fi-nya sama.")
                                    .foregroundStyle(.secondary)
                                    .font(.callout)
                            }
                        }
                        ForEach(client.discovered) { host in
                            Button {
                                selectedIP = host.ip
                            } label: {
                                HStack {
                                    Image(systemName: selectedIP == host.ip
                                          ? "laptopcomputer.and.arrow.down"
                                          : "laptopcomputer")
                                    VStack(alignment: .leading) {
                                        Text(host.name.isEmpty ? host.ip : host.name)
                                            .fontWeight(.semibold)
                                        Text("\(host.ip) • layar \(host.screen)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if selectedIP == host.ip {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.green)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        Divider()
                        TextField("Atau ketik IP PC manual (contoh 192.168.1.10)", text: $manualIP)
                            .keyboardType(.decimalPad)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: manualIP) { _, v in
                                if !v.isEmpty { selectedIP = v }
                            }
                    }
                    .padding(.vertical, 4)
                }

                GroupBox("PIN dari jendela TabPen di PC") {
                    TextField("PIN 4 digit", text: $pin)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .font(.title3.monospaced())
                }

                if let err = client.errorMessage {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                }

                Button {
                    client.connect(ip: effectiveIP, port: 8787, pin: pin)
                } label: {
                    HStack {
                        if client.connecting { ProgressView() }
                        Text(client.connecting ? "Menghubungkan…" : "Hubungkan")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(.black)
                .disabled(effectiveIP.isEmpty || pin.count < 4 || client.connecting)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Cara pakai").fontWeight(.semibold)
                    Text("1. Jalankan TabPen.exe di PC, Allow firewall-nya.")
                    Text("2. Pilih PC di atas, masukin PIN yang tampil di PC.")
                    Text("3. Gambar pakai pencil. Jari buat geser kursor tanpa klik, tap jari buat klik.")
                    Text("Pertama kali iOS bakal nanya izin Local Network — pilih Allow, itu buat nemu PC di Wi-Fi.")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
    }

    private var usbPanel: some View {
        GroupBox("Koneksi USB") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(client.usbArmed
                         ? "Menunggu PC lewat kabel… colok iPad ke PC pakai kabel data, jalankan TabPen.exe di PC. PC nyambung sendiri, tanpa PIN."
                         : "USB dimatikan dari tombol Putus.")
                        .font(.callout)
                }
                Text("Kalau iPad nanya Trust This Computer, pilih Trust. Di PC, app Apple Devices / iTunes harus terinstall biar layanan USB Apple jalan.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !client.usbArmed {
                    Button("Sambungkan USB lagi") { client.armUSB() }
                        .buttonStyle(.borderedProminent)
                        .tint(.white)
                        .foregroundStyle(.black)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var effectiveIP: String {
        if !manualIP.isEmpty { return manualIP }
        if !selectedIP.isEmpty { return selectedIP }
        return client.discovered.first?.ip ?? ""
    }

    // MARK: - Layar gambar

    private var canvasScreen: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Mode", selection: $mode) {
                    ForEach(DrawMode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 168)

                Toggle("Geser", isOn: $geser)
                    .toggleStyle(.switch)
                    .fixedSize()
                Toggle("Palsu", isOn: $fakePressure)
                    .toggleStyle(.switch)
                    .fixedSize()
                Picker("Layout", selection: $layoutProfile) {
                    Text("Gambar").tag("gambar")
                    Text("Vektor").tag("vektor")
                    Text("Umum").tag("umum")
                }
                .pickerStyle(.segmented)
                .frame(width: 204)
                Button {
                    precision.toggle()
                } label: {
                    Image(systemName: "scope")
                        .foregroundStyle(precision ? .yellow : .white)
                }
                Button {
                    showRadial = true
                } label: {
                    Image(systemName: "circle.grid.cross")
                }

                Spacer()

                Text(client.transport)
                    .fontWeight(.bold)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.white.opacity(0.12))
                    .clipShape(Capsule())
                hudText("gauge.with.dots.needle.33percent",
                        String(format: "%.2f", client.lastPressure))
                hudText("waveform.path.ecg", "\(client.eventsPerSec)/dtk")
                hudText("timer", client.pingMs.map { "\($0) ms" } ?? "-")

                Button {
                    shortcutVisible.toggle()
                } label: {
                    Image(systemName: shortcutVisible ? "sidebar.left" : "sidebar.squares.left")
                }
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                Button("Putus", role: .destructive) {
                    client.disconnect()
                }
                .lineLimit(1)
                .fixedSize()
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(red: 0.09, green: 0.09, blue: 0.11))

            ZStack(alignment: shortcutSide == "kanan" ? .trailing : .leading) {
                CanvasView(client: client, mode: mode, geser: geser,
                           fakePressure: fakePressure, smoothing: smoothing,
                           pressureGamma: gamma, rotate180: rotate180,
                           instantTrail: instantTrail, precision: precision,
                           offsetX: offsetX, offsetY: offsetY,
                           areaPercent: areaPercent)
                if shortcutVisible {
                    shortcutBar
                        .padding(shortcutSide == "kanan" ? .trailing : .leading, 6)
                }
                dialControl
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: shortcutSide == "kanan" ? .bottomLeading : .bottomTrailing)
                    .padding(14)
                if showRadial {
                    radialMenu
                }
            }
        }
    }

    // MARK: - Shortcut animator

    struct ShortcutAction: Identifiable {
        let id: String
        let icon: String
        let label: String
        let mods: Int
        let vk: Int
    }

    private var layoutActions: [ShortcutAction] {
        switch layoutProfile {
        case "vektor":
            return [
                .init(id: "undo", icon: "arrow.uturn.backward", label: "Undo", mods: 1, vk: 0x5A),
                .init(id: "redo", icon: "arrow.uturn.forward", label: "Redo", mods: 3, vk: 0x5A),
                .init(id: "move", icon: "arrow.up.and.down.and.arrow.left.and.right", label: "Move", mods: 0, vk: 0x56),
                .init(id: "node", icon: "point.3.connected.trianglepath.dotted", label: "Node", mods: 0, vk: 0x41),
                .init(id: "pen", icon: "pencil.tip", label: "Pen", mods: 0, vk: 0x50),
                .init(id: "brush", icon: "paintbrush.pointed", label: "Brush", mods: 0, vk: 0x42),
                .init(id: "fit", icon: "arrow.up.left.and.arrow.down.right", label: "Fit", mods: 1, vk: 0x30),
                .init(id: "save", icon: "square.and.arrow.down", label: "Save", mods: 1, vk: 0x53),
            ]
        case "umum":
            return [
                .init(id: "undo", icon: "arrow.uturn.backward", label: "Undo", mods: 1, vk: 0x5A),
                .init(id: "redo", icon: "arrow.uturn.forward", label: "Redo", mods: 3, vk: 0x5A),
                .init(id: "copy", icon: "doc.on.doc", label: "Copy", mods: 1, vk: 0x43),
                .init(id: "paste", icon: "doc.on.clipboard", label: "Paste", mods: 1, vk: 0x56),
                .init(id: "fit", icon: "arrow.up.left.and.arrow.down.right", label: "Fit", mods: 1, vk: 0x30),
                .init(id: "save", icon: "square.and.arrow.down", label: "Save", mods: 1, vk: 0x53),
            ]
        default: // gambar
            return [
                .init(id: "undo", icon: "arrow.uturn.backward", label: "Undo", mods: 1, vk: 0x5A),
                .init(id: "redo", icon: "arrow.uturn.forward", label: "Redo", mods: 3, vk: 0x5A),
                .init(id: "brush", icon: "paintbrush.pointed", label: "Brush", mods: 0, vk: 0x42),
                .init(id: "eraser", icon: "eraser", label: "Eraser", mods: 0, vk: 0x45),
                .init(id: "eyedropper", icon: "eyedropper", label: "Pipet", mods: 0, vk: 0x49),
                .init(id: "kecil", icon: "minus.circle", label: "Kecil", mods: 0, vk: 0xDB),
                .init(id: "besar", icon: "plus.circle", label: "Besar", mods: 0, vk: 0xDD),
                .init(id: "save", icon: "square.and.arrow.down", label: "Save", mods: 1, vk: 0x53),
            ]
        }
    }

    private var shortcutBar: some View {
        VStack(spacing: 8) {
            ForEach(layoutActions) { a in
                shortcutButton(a.icon, label: a.label, active: activeTool == a.id) {
                    activeTool = a.id
                    client.sendKey(mods: a.mods, vk: a.vk)
                }
            }
            // Tahan = Space (pan canvas di kebanyakan app gambar).
            VStack(spacing: 2) {
                Image(systemName: "hand.draw")
                Text("Pan").font(.caption2)
            }
            .frame(width: 46, height: 48)
            .background(Color.white.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !spaceHeld {
                            spaceHeld = true
                            client.sendKey(mods: 0, vk: 0x20, action: 1)
                        }
                    }
                    .onEnded { _ in
                        spaceHeld = false
                        client.sendKey(mods: 0, vk: 0x20, action: 2)
                    }
            )
        }
        .padding(6)
        .background(Color.black.opacity(0.28))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Radial menu ala Wacom

    private var radialMenu: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture { showRadial = false }
            ForEach(Array(layoutActions.enumerated()), id: \.element.id) { i, a in
                let angle = Double(i) / Double(max(1, layoutActions.count)) * 2 * .pi - .pi / 2
                Button {
                    activeTool = a.id
                    client.sendKey(mods: a.mods, vk: a.vk)
                    showRadial = false
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: a.icon)
                        Text(a.label).font(.caption2)
                    }
                    .frame(width: 64, height: 64)
                    .background(Color.white.opacity(0.16))
                    .foregroundStyle(.white)
                    .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .offset(x: cos(angle) * 118, y: sin(angle) * 118)
            }
            VStack(spacing: 2) {
                Image(systemName: "xmark")
                Text("Tutup").font(.caption2)
            }
            .frame(width: 64, height: 64)
            .background(Color.white.opacity(0.28))
            .foregroundStyle(.white)
            .clipShape(Circle())
            .onTapGesture { showRadial = false }
        }
    }

    // MARK: - Dial virtual ala touch ring XP-Pen

    @State private var dialAccum: CGFloat = 0

    private var dialControl: some View {
        VStack(spacing: 2) {
            Image(systemName: dialZoom ? "magnifyingglass" : "paintbrush.pointed")
            Text(dialZoom ? "Zoom" : "Brush").font(.caption2)
            Text("geser ↕").font(.caption2).foregroundStyle(.secondary)
        }
        .frame(width: 64, height: 64)
        .background(Color.black.opacity(0.35))
        .foregroundStyle(.white)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
        .onTapGesture { dialZoom.toggle() }
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { v in
                    dialAccum += v.translation.height - (dialLast ?? v.translation.height)
                    dialLast = v.translation.height
                    while dialAccum < -14 {
                        dialStep(up: true)
                        dialAccum += 14
                    }
                    while dialAccum > 14 {
                        dialStep(up: false)
                        dialAccum -= 14
                    }
                }
                .onEnded { _ in
                    dialLast = nil
                    dialAccum = 0
                }
        )
    }

    @State private var dialLast: CGFloat?

    private func dialStep(up: Bool) {
        if dialZoom {
            client.sendWheel(mods: 1, dx: 0, dy: up ? 120 : -120)
        } else {
            client.sendKey(mods: 0, vk: up ? 0xDD : 0xDB) // ] / [
        }
    }

    @State private var spaceHeld = false

    private func shortcutButton(_ icon: String, label: String, active: Bool = false,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                Text(label).font(.caption2)
            }
            .frame(width: 46, height: 48)
            .background(active ? Color.white.opacity(0.28) : Color.white.opacity(0.10))
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Pengaturan

    private func applyStreamSettings() {
        client.streamW = streamW
        client.streamQ = streamQ
        client.streamFPS = streamFPS
        client.sendStreamSettings()
    }

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Section("Stream layar (mode Cintiq) — tradeoff delay vs tajam") {
                    HStack {
                        presetButton("Cepat", w: 1152, q: 55, fps: 30)
                        presetButton("Seimbang", w: 1600, q: 70, fps: 30)
                        presetButton("Tajam", w: 1920, q: 82, fps: 24)
                    }
                    sliderRow("Resolusi", value: Binding(
                        get: { Double(streamW) },
                        set: { streamW = Int($0); applyStreamSettings() }),
                        range: 960...1920, step: 64, format: "\(streamW)px")
                    sliderRow("Kualitas", value: Binding(
                        get: { Double(streamQ) },
                        set: { streamQ = Int($0); applyStreamSettings() }),
                        range: 40...92, step: 1, format: "\(streamQ)")
                    sliderRow("FPS", value: Binding(
                        get: { Double(streamFPS) },
                        set: { streamFPS = Int($0); applyStreamSettings() }),
                        range: 15...60, step: 1, format: "\(streamFPS)")
                    Text("Resolusi/kualitas naik = gambar tajam tapi delay nambah. FPS naik = gerakan halus tapi CPU PC lebih kerja.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Pencil") {
                    sliderRow("Smoothing garis", value: $smoothing,
                              range: 0...0.85, step: 0.05,
                              format: String(format: "%.2f", smoothing))
                    sliderRow("Kurva pressure", value: $gamma,
                              range: 0.5...2.0, step: 0.1,
                              format: String(format: "%.1f", gamma))
                    Text("Smoothing tinggi = garis mulus tapi terasa melayang. Kurva di bawah 1 = pressure ringan lebih tebal, di atas 1 = harus nekan lebih keras.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Jejak instan lokal (anti terasa delay)", isOn: $instantTrail)
                    Toggle("Putar 180° (kidal / iPad terbalik)", isOn: $rotate180)
                }
                Section("Layout & profil aplikasi") {
                    Picker("Layout shortcut", selection: $layoutProfile) {
                        Text("Gambar").tag("gambar")
                        Text("Vektor").tag("vektor")
                        Text("Umum").tag("umum")
                    }
                    Toggle("Profil otomatis dari aplikasi aktif PC", isOn: $autoProfile)
                    Text(client.activeApp.isEmpty
                         ? "Aplikasi aktif PC belum terbaca (profil otomatis lewat USB)."
                         : "Aplikasi aktif PC: \(client.activeApp)")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Affinity/Illustrator/Inkscape otomatis layout Vektor, Krita/Photoshop/Clip Studio layout Gambar, Blender layout Umum.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Kalibrasi & area mapping") {
                    sliderRow("Offset X", value: $offsetX, range: -30...30, step: 1,
                              format: "\(Int(offsetX))px")
                    sliderRow("Offset Y", value: $offsetY, range: -30...30, step: 1,
                              format: "\(Int(offsetY))px")
                    sliderRow("Area aktif Intuos", value: $areaPercent, range: 50...100, step: 5,
                              format: "\(Int(areaPercent))%")
                    Text("Offset buat kalau ujung pencil meleset dari kursor. Area aktif memperkecil permukaan Intuos biar gerakan tangan lebih pendek. Precision mode ada di tombol scope di toolbar.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Tes pressure") {
                    PressurePad(gamma: gamma)
                        .frame(height: 140)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    Text("Coret di kotak ini pakai pencil. Garis makin tebal pas nekan makin keras, ngikutin kurva pressure di atas.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Shortcut & Gesture") {
                    Toggle("Tampilkan bar shortcut", isOn: $shortcutVisible)
                    Picker("Posisi bar shortcut", selection: $shortcutSide) {
                        Text("Kiri").tag("kiri")
                        Text("Kanan").tag("kanan")
                    }
                    Text("Cubit 2 jari = zoom in/out, geser 2 jari = pan canvas. Tap 2 jari = Undo, tap 3 jari = Redo. Drag 1 jari = geser kursor, tap 1 jari = klik.")
                        .font(.callout)
                }
            }
            .navigationTitle("Pengaturan TabPen")
            .toolbar {
                Button("Selesai") { showSettings = false }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func presetButton(_ label: String, w: Int, q: Int, fps: Int) -> some View {
        Button(label) {
            streamW = w; streamQ = q; streamFPS = fps
            applyStreamSettings()
        }
        .buttonStyle(.bordered)
        .tint(streamW == w && streamQ == q ? .white : .gray)
    }

    private func sliderRow(_ label: String, value: Binding<Double>,
                           range: ClosedRange<Double>, step: Double,
                           format: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                Spacer()
                Text(format).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    private func hudText(_ icon: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).foregroundStyle(.secondary)
            Text(value).fontWeight(.semibold).monospacedDigit()
        }
        .lineLimit(1)
        .fixedSize()
    }
}


// MARK: - Pressure test pad

struct PressurePad: UIViewRepresentable {
    var gamma: Double
    func makeUIView(context: Context) -> PressurePadView {
        let v = PressurePadView()
        v.gamma = gamma
        return v
    }
    func updateUIView(_ v: PressurePadView, context: Context) {
        v.gamma = gamma
    }
}

final class PressurePadView: UIView {
    var gamma: Double = 1
    private var segments: [(CGPoint, CGPoint, CGFloat)] = []
    private var last: CGPoint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0.12, alpha: 1)
        isMultipleTouchEnabled = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) tidak dipakai") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setStrokeColor(UIColor.white.cgColor)
        ctx.setLineCap(.round)
        for (a, b, w) in segments {
            ctx.setLineWidth(w)
            ctx.beginPath()
            ctx.move(to: a)
            ctx.addLine(to: b)
            ctx.strokePath()
        }
    }

    private func handle(_ touches: Set<UITouch>, event: UIEvent?, ended: Bool) {
        guard let t = touches.first else { return }
        if ended {
            last = nil
            return
        }
        for ct in event?.coalescedTouches(for: t) ?? [t] {
            let p = ct.location(in: self)
            var pressure = 0.5
            if ct.type == .pencil, ct.maximumPossibleForce > 0 {
                pressure = Double(ct.force / ct.maximumPossibleForce)
            }
            let w = CGFloat(1 + pow(pressure, gamma) * 14)
            if let last {
                segments.append((last, p, w))
                if segments.count > 800 { segments.removeFirst(segments.count - 800) }
            }
            last = p
        }
        setNeedsDisplay()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        last = nil
        handle(touches, event: event, ended: false)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        handle(touches, event: event, ended: false)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        handle(touches, event: event, ended: true)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        handle(touches, event: event, ended: true)
    }
}
