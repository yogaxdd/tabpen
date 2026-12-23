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
            client.start()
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

                Button("Putus", role: .destructive) {
                    client.disconnect()
                }
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(red: 0.09, green: 0.09, blue: 0.11))

            CanvasView(client: client, mode: mode, geser: geser,
                       fakePressure: fakePressure)
        }
    }

    private func hudText(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(value).fontWeight(.semibold).monospacedDigit()
        }
    }
}
