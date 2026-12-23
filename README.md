# TabPen v0.4.0

iPad jadi drawing tablet buat PC Windows. Dua mode dalam satu aplikasi:

- **Mode Intuos** — layar iPad kosong (grid), tangan gambar di iPad, mata lihat monitor PC.
- **Mode Cintiq** — layar PC tampil di iPad, gambar langsung di atasnya.

v0.4 adalah **aplikasi native iPad** (`.ipa`, install lewat SideStore) + host `TabPen.exe` di PC,
dengan dua jalur koneksi:

- **USB (kabel, paling smooth)** — PC nyambung ke app iPad lewat tunnel usbmux Apple,
  data pencil dan stream layar jalan di kabel, tanpa Wi-Fi dan tanpa PIN.
- **Wi-Fi** — discovery otomatis + PIN, data pencil lewat UDP biner.

Jalur Safari masih ada sebagai cadangan tanpa install.

## Cara pakai

1. Di PC: jalankan `TabPen.exe`.
   - "Windows protected your PC" → **More info → Run anyway** (exe buatan sendiri, belum ditandatangani).
   - Windows Firewall → **Allow / Izinkan** (Private network).
   - Jendela TabPen menampilkan **PIN 4 digit** buat app iPad.
2. Di iPad: install `TabPen-unsigned.ipa` lewat **SideStore** (sama kayak CodePad/ValoStore,
   refresh 7 hari berlaku). Pertama kali buka, iOS nanya izin **Local Network → Allow**.
3. **USB**: colok iPad ke PC pakai kabel data, buka app TabPen (mode USB), PC nyambung
   sendiri. Kalau iPad nanya Trust This Computer, pilih Trust. Di PC, app Apple Devices
   (atau iTunes) harus terinstall biar layanan USB Apple jalan.
   **Wi-Fi**: app otomatis nemu PC di Wi-Fi yang sama, pilih PC-nya, masukin PIN, **Hubungkan**.
4. Gambar pakai pencil. Ganti Intuos/Cintiq dari tombol di atas.

Tanpa app juga bisa: buka alamat `http://192.168.x.x:8787/?k=...` yang tampil di PC lewat Safari.

## Kursor tanpa klik (pengganti hover)

iPad A16 + pencil-nya **tidak punya hover** — pencil baru terdeteksi saat menyentuh layar,
jadi sentuh = klik, tidak bisa melayang kayak Wacom. Itu batas hardware, bukan bug.
Penggantinya di TabPen:

- **Drag jari** di area gambar = kursor bergerak tanpa klik. **Tap jari** = klik.
- Toggle **Geser** = pencil cuma mindahin kursor, tidak klik/gambar. Matikan buat gambar lagi.

## Setting aplikasi gambar (biar pressure kebaca)

TabPen mengirim pen sebagai **Windows Ink**:

- **Krita**: Settings → Configure Krita → Tablet → **Windows 8+ Pointer Input (Windows Ink)**, restart Krita.
- **Clip Studio Paint**: Preferences → Tablet → **Tablet PC**.
- **Photoshop** versi baru: default sudah Windows Ink.

## Soal pressure

Pressure tergantung pencil-nya, bukan software-nya:

- Apple Pencil gen 1 (adapter di iPad A16): pressure asli.
- Apple Pencil USB-C / stylus murah: tidak ada pressure, garis rata.
  Toggle **Pressure palsu** mengakali dari kecepatan gerakan.
- Angka **Pressure** di HUD harus berubah saat menekan. Diam di 0.50 = pencil tidak kirim pressure.

## Batasan yang masih ada

- **Mirror saja**: yang tampil di iPad layar utama PC, bukan monitor kedua/extend.
- **Stream Cintiq masih MJPEG** (latency gambar puluhan–ratusan ms tergantung Wi-Fi).
  Mode Intuos latency-nya jauh lebih kecil. H.264 hardware decode rencana berikutnya.
- **Stream Cintiq USB masih JPEG per frame** (bukan H.264), jadi delay gambarnya kecil
  tapi tidak nol. Pencil-nya yang harusnya terasa nyaris instan lewat kabel.
- Nulis di kotak Search Windows bakal memicu panel handwriting Windows — itu fitur Windows,
  bukan TabPen. Tes gambar di Krita/Paint biar kerasa aslinya.

## Kalau bermasalah

Kirim: file `tabpen.log` (sebelah exe), screenshot HUD app (Pressure/Event/Ping),
mode apa, aplikasi gambar apa. Gejala umum:

- **PC tidak ditemukan**: Wi-Fi beda, firewall belum Allow, atau izin Local Network ditolak
  (Settings iPad → TabPen → Local Network). Bisa juga ketik IP PC manual di app.
- **PIN salah**: PIN berubah tiap TabPen.exe dijalankan ulang, lihat yang terbaru di jendela PC.
- **Kursor jalan tapi garis tidak keluar**: setting tablet aplikasi gambar belum Windows Ink.

## Source

- Host PC: Go murni tanpa dependency (`main.go`, `udp.go`, `ws.go`, `pen_windows.go`, `client.html`).
  Build ulang: install Go, jalankan `build.bat`. Tes protokol: `go test ./...`.
- App iPad: SwiftUI + UIKit di `ios/`, build unsigned IPA lewat GitHub Actions
  (`.github/workflows/build-ipa.yml`), pola sama dengan CodePad/ValoStore.
- Repo: https://github.com/yogaxdd/tabpen

## Fitur v0.4

- **Pengaturan bisa diatur sendiri** (tombol slider di toolbar app): preset stream
  Cepat/Seimbang/Tajam + slider resolusi, kualitas, FPS. Ini tradeoff delay vs tajam,
  kamu yang pegang.
- **Jejak instan lokal**: garis abu muncul seketika di ujung pencil di iPad, jadi delay
  stream tidak terasa. Bisa dimatikan di pengaturan.
- **Tombol shortcut animator** di sisi kiri: Undo, Redo, Brush (B), Eraser (E),
  ukuran brush [ ], Save (Ctrl+S), tahan Pan (Space).
- **Gesture**: tap 2 jari = Undo, tap 3 jari = Redo.
- **Smoothing garis** dan **kurva pressure** bisa diatur, **putar 180°** buat kidal.

Yang masih belum: layar extend/monitor kedua (butuh driver display virtual) dan
stream H.264 hardware (encoder di host). Delay nol mutlak juga tidak ada di tablet
gambar mana pun; target TabPen pencil lewat kabel hitungan milidetik dan gambar
balik ke iPad sepuluhan ms.
