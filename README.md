# TabPen

[🇮🇩 Bahasa Indonesia](README.md) · [🇬🇧 English](README.en.md)

**iPad jadi pen display dan graphics tablet buat PC Windows** — alternatif Wacom
Cintiq/Intuos dan XP-Pen, dibuat sendiri. Dua mode dalam satu aplikasi:

- **Mode Cintiq** — layar PC tampil di iPad, gambar langsung di atasnya.
- **Mode Intuos** — layar iPad kosong, tangan gambar di iPad, mata lihat monitor PC.

TabPen terdiri dari **aplikasi native iPad** (`.ipa`, install lewat SideStore) +
host `TabPen.exe` di PC (Go, satu file, tanpa install), dengan dua jalur koneksi:

- **USB (kabel, paling smooth)** — PC nyambung ke app iPad lewat tunnel usbmux
  Apple, data pencil dan stream layar jalan di kabel, tanpa Wi-Fi dan tanpa PIN.
  Teruji ping **2 ms** di iPad A16 + Lenovo LOQ.
- **Wi-Fi** — discovery otomatis + PIN 4 digit, data pencil lewat UDP biner.

Jalur Safari juga masih ada sebagai cadangan tanpa install apa pun di iPad.

## Fitur

### Menggambar
- Pen dikirim sebagai **Windows Ink** (synthetic pen injection), lengkap dengan
  pressure dan tilt kalau pencil-nya mendukung.
- **Jejak instan lokal** — garis muncul seketika di ujung pencil mode Cintiq
  biar tidak terasa delay, hilang sendiri sesudah stroke selesai.
- **Smoothing garis** dan **kurva pressure** yang bisa diatur, plus
  **pressure test pad** di pengaturan.
- **Pressure palsu** dari kecepatan gerakan buat pencil tanpa pressure.
- Stream layar Cintiq bisa diatur sendiri: preset Cepat/Seimbang/Tajam atau
  slider resolusi, kualitas, dan FPS (tradeoff delay vs tajam). Encoder JPEG
  native GDI+ di host, fallback otomatis ke encoder Go.

### Kontrol ala Wacom / XP-Pen
- **Layout shortcut Gambar / Vektor / Umum** — set tombolnya beda per jenis
  kerja. Vektor: Move, Node, Pen, Brush, Fit, Save. Gambar: Brush, Eraser,
  Pipet, brush kecil/besar, Undo/Redo, Save.
- **Profil otomatis per aplikasi** — host membaca aplikasi aktif di PC lewat
  USB; Affinity/Illustrator/Inkscape otomatis layout Vektor,
  Krita/Photoshop/Clip Studio layout Gambar, Blender layout Umum.
- **Radial menu** 8 aksi ngikutin layout aktif.
- **Dial virtual** di pojok layar buat brush size, tap buat ganti jadi zoom.
- **Bar shortcut** bisa disembunyikan dan dipindah kiri/kanan.
- **Precision mode** — area gambar diperkecil di tengah biar node/detail kecil
  gampang kena.
- **Kalibrasi offset** X/Y dan **area aktif Intuos** yang bisa diatur.
- **Pan** toggle Space: tap nyala, drag pencil geser canvas, tap lagi mati.
- Putar 180° buat kidal / iPad terbalik.

### Gesture
- **Cubit 2 jari** = zoom in/out di titik cubitan (Ctrl+scroll).
- **Geser 2 jari** = pan canvas, konten mengikuti jari.
- **Tap 2 jari** = Undo, **tap 3 jari** = Redo.
- **Drag 1 jari** = geser kursor tanpa klik, **tap 1 jari** = klik
  (pengganti hover, lihat di bawah).

## Cara pakai

1. Di PC: jalankan `TabPen.exe`.
   - "Windows protected your PC" → **More info → Run anyway**
     (exe buatan sendiri, belum ditandatangani publisher).
   - Windows Firewall → **Allow / Izinkan** (Private network).
   - Jendela TabPen menampilkan **PIN 4 digit** buat jalur Wi-Fi.
2. Di iPad: install `TabPen-unsigned.ipa` lewat **SideStore**
   (akun Apple gratis: maks 3 app aktif, refresh 7 hari).
   Pertama kali buka, iOS nanya izin **Local Network → Allow**.
3. **USB**: colok iPad ke PC pakai kabel data, buka app TabPen (mode USB
   default), PC nyambung sendiri tanpa PIN. Kalau iPad nanya
   Trust This Computer, pilih Trust. Di PC, app **Apple Devices** (atau
   iTunes) harus terinstall biar layanan USB Apple jalan.
   **Wi-Fi**: app otomatis menemukan PC di Wi-Fi yang sama, pilih PC-nya,
   masukkan PIN, **Hubungkan**.
4. Gambar pakai pencil. Ganti Intuos/Cintiq dari tombol di atas.

Tanpa app juga bisa: buka alamat `http://192.168.x.x:8787/?k=...` yang tampil
di jendela host lewat Safari iPad.

## Setting aplikasi gambar (biar pressure kebaca)

TabPen mengirim pen sebagai **Windows Ink**:

- **Krita**: Settings → Configure Krita → Tablet →
  **Windows 8+ Pointer Input (Windows Ink)**, restart Krita.
- **Clip Studio Paint**: Preferences → Tablet → **Tablet PC**.
- **Photoshop** versi baru: default sudah Windows Ink.
- **Affinity**: langsung jalan, teruji buat kerja vector dan pixel.

## Kursor tanpa klik (pengganti hover)

iPad A16 + pencil-nya **tidak punya hover** — pencil baru terdeteksi saat
menyentuh layar, jadi sentuh = klik, tidak bisa melayang kayak Wacom.
Itu batas hardware, bukan bug. Penggantinya di TabPen:

- **Drag jari** di area gambar = kursor bergerak tanpa klik. **Tap jari** = klik.
- Toggle **Geser** = pencil cuma memindahkan kursor, tidak klik/gambar.
  Matikan buat gambar lagi.

## Soal pressure

Pressure tergantung pencil-nya, bukan software-nya:

- Apple Pencil gen 1 (pakai adapter di iPad A16): pressure asli.
- Apple Pencil USB-C / stylus murah: tidak ada pressure, garis rata.
  Toggle **Palsu** (pressure palsu) mengakali dari kecepatan gerakan.
- Angka pressure di HUD harus berubah saat menekan.

## Batasan yang masih ada

- Mirror layar utama saja; belum monitor kedua/extend
  (itu butuh virtual display driver terpisah).
- Stream Cintiq masih JPEG per frame, belum H.264 hardware.
  Delay nol mutlak tidak ada, termasuk di Wacom asli; lewat kabel pencil-nya
  milidetik, gambar layar balik ke iPad tetap puluhan ms.
- Multi-monitor belum dibuat.
- Tombol fisik pencil, hover, dan eraser ujung belakang tidak bisa
  dimiripin — itu hardware.
- Host belum ditandatangani publisher; SmartScreen bisa muncul.
- PIN Wi-Fi berubah tiap host restart kecuali flag `-pin`.
- Free Apple ID/SideStore: 3 app aktif dan refresh 7 hari.

## Build sendiri

- Host: Go, `go build` biasa; cross-compile Windows:
  `GOOS=windows GOARCH=amd64 go build -trimpath -ldflags='-s -w' -o TabPen.exe .`
- App iPad: SwiftUI + UIKit, bundle `com.yogaxdd.tabpen`, target iOS 17+.
  IPA unsigned dibangun otomatis oleh GitHub Actions tiap push
  (`.github/workflows/`), atau Codemagic (`codemagic.yaml`) sebagai cadangan.
  Install hasilnya lewat SideStore.

## Lisensi

Proyek pribadi buat belajar dan dipakai sendiri. Silakan fork dan utak-atik.
