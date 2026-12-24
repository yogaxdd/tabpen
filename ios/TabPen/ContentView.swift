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
            HStack(spacing: 14) {
                Picker("Mode", selection: $mode) {
                    ForEach(DrawMode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 190)

                Toggle("Geser", isOn: $geser)
                    .toggleStyle(.switch)
                    .fixedSize()
                Toggle("Pressure palsu", isOn: $fakePressure)
                    .toggleStyle(.switch)
                    .fixedSize()

                Spacer()

                Text(client.transport)
                    .fontWeight(.bold)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.white.opacity(0.12))
                    .clipShape(Capsule())
                hudText("Pressure", String(format: "%.2f", client.lastPressure))
                hudText("Event", "\(client.eventsPerSec)/dtk")
                hudText("Ping", client.pingMs.map { "\($0) ms" } ?? "-")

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
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(red: 0.09, green: 0.09, blue: 0.11))

            ZStack(alignment: shortcutSide == "kanan" ? .trailing : .leading) {
                CanvasView(client: client, mode: mode, geser: geser,
                           fakePressure: fakePressure, smoothing: smoothing,
                           pressureGamma: gamma, rotate180: rotate180,
                           instantTrail: instantTrail)
                if shortcutVisible {
                    shortcutBar
                        .padding(shortcutSide == "kanan" ? .trailing : .leading, 6)
                }
            }
        }
    }

    // MARK: - Shortcut animator

    private var shortcutBar: some View {
        VStack(spacing: 8) {
            shortcutButton("arrow.uturn.backward", label: "Undo") {
                client.sendKey(mods: 1, vk: 0x5A)
            }
            shortcutButton("arrow.uturn.forward", label: "Redo") {
                client.sendKey(mods: 3, vk: 0x5A)
            }
            shortcutButton("paintbrush.pointed", label: "Brush", active: activeTool == "brush") {
                activeTool = "brush"
                client.sendKey(mods: 0, vk: 0x42) // B
            }
            shortcutButton("eraser", label: "Eraser", active: activeTool == "eraser") {
                activeTool = "eraser"
                client.sendKey(mods: 0, vk: 0x45) // E
            }
            shortcutButton("minus.circle", label: "Kecil") {
                client.sendKey(mods: 0, vk: 0xDB) // [
            }
            shortcutButton("plus.circle", label: "Besar") {
                client.sendKey(mods: 0, vk: 0xDD) // ]
            }
            shortcutButton("square.and.arrow.down", label: "Save") {
                client.sendKey(mods: 1, vk: 0x53) // Ctrl+S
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

    private func hudText(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(value).fontWeight(.semibold).monospacedDigit()
        }
    }
}
