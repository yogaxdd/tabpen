# TabPen

[🇮🇩 Bahasa Indonesia](README.md) · [🇬🇧 English](README.en.md)

**Turn your iPad into a pen display and graphics tablet for a Windows PC** —
a DIY alternative to a Wacom Cintiq/Intuos or XP-Pen. Two modes in one app:

- **Cintiq mode** — your PC screen shows on the iPad, draw right on top of it.
- **Intuos mode** — blank iPad surface, hand draws on the iPad, eyes on the PC monitor.

TabPen is a **native iPad app** (`.ipa`, sideloaded via SideStore) plus a
`TabPen.exe` host on the PC (Go, single file, no installer), with two
connection paths:

- **USB (cable, smoothest)** — the PC connects to the iPad app through Apple's
  usbmux tunnel; pen data and screen stream travel over the cable, no Wi-Fi,
  no PIN. Tested at **2 ms ping** on an iPad A16 + Lenovo LOQ.
- **Wi-Fi** — automatic discovery + 4-digit PIN, pen data over binary UDP.

A Safari fallback is also built in, no iPad install needed.

## Features

### Drawing
- Pen is injected as **Windows Ink** (synthetic pen input), including pressure
  and tilt when the pencil supports them.
- **Instant local trail** — the line appears immediately under the pencil tip
  in Cintiq mode so it doesn't feel laggy, then fades after the stroke.
- Adjustable **line smoothing** and **pressure curve**, plus a
  **pressure test pad** in settings.
- **Fake pressure** from stroke speed for pencils without pressure.
- Adjustable Cintiq screen stream: Fast/Balanced/Sharp presets or manual
  resolution, quality, and FPS sliders (latency vs sharpness tradeoff).
  Native GDI+ JPEG encoder on the host, automatic fallback to a Go encoder.

### Wacom / XP-Pen style controls
- **Drawing / Vector / General shortcut layouts** — different button sets per
  kind of work. Vector: Move, Node, Pen, Brush, Fit, Save. Drawing: Brush,
  Eraser, Eyedropper, brush size down/up, Undo/Redo, Save.
- **Automatic per-app profiles** — the host reads the active PC app over USB;
  Affinity/Illustrator/Inkscape switch to the Vector layout,
  Krita/Photoshop/Clip Studio to Drawing, Blender to General.
- **Radial menu** with 8 actions following the active layout.
- **Virtual dial** in the corner for brush size, tap to switch to zoom.
- Shortcut bar can be hidden and moved to the left or right side.
- **Precision mode** — shrinks the drawing area to the center so small
  nodes/details are easier to hit.
- **Offset calibration** X/Y and adjustable **Intuos active area**.
- **Pan** as a Space toggle: tap on, drag the pencil to pan the canvas,
  tap again to turn off.
- Rotate 180° for left-handed use / upside-down iPad.

### Gestures
- **Two-finger pinch** = zoom in/out at the pinch point (Ctrl+scroll).
- **Two-finger drag** = pan the canvas, content follows your fingers.
- **Two-finger tap** = Undo, **three-finger tap** = Redo.
- **One-finger drag** = move the cursor without clicking,
  **one-finger tap** = click (hover replacement, see below).

## How to use

1. On the PC: run `TabPen.exe`.
   - "Windows protected your PC" → **More info → Run anyway**
     (self-built exe, not publisher-signed).
   - Windows Firewall → **Allow** (Private network).
   - The TabPen window shows a **4-digit PIN** for the Wi-Fi path.
2. On the iPad: install `TabPen-unsigned.ipa` via **SideStore**
   (free Apple ID: max 3 active apps, 7-day refresh).
   On first launch iOS asks for **Local Network → Allow**.
3. **USB**: plug the iPad into the PC with a data cable, open the TabPen app
   (USB is the default mode), the PC connects by itself, no PIN. If the iPad
   asks to Trust This Computer, choose Trust. **Apple Devices** (or iTunes)
   must be installed on the PC so Apple's USB service runs.
   **Wi-Fi**: the app finds the PC on the same Wi-Fi automatically, pick it,
   enter the PIN, tap **Hubungkan** (Connect).
4. Draw with the pencil. Switch Intuos/Cintiq from the top buttons.

No app? Open the `http://192.168.x.x:8787/?k=...` address shown in the host
window in iPad Safari.

## Drawing app settings (so pressure works)

TabPen sends the pen as **Windows Ink**:

- **Krita**: Settings → Configure Krita → Tablet →
  **Windows 8+ Pointer Input (Windows Ink)**, restart Krita.
- **Clip Studio Paint**: Preferences → Tablet → **Tablet PC**.
- **Photoshop** (recent versions): Windows Ink by default.
- **Affinity**: works out of the box, tested for vector and pixel work.

## Cursor without clicking (hover replacement)

The iPad A16 and its pencils have **no hover** — the pencil is only detected
when it touches the screen, so touch = click, no floating like a Wacom.
That's a hardware limit, not a bug. TabPen's replacements:

- **Drag a finger** on the drawing area = cursor moves without clicking.
  **Tap a finger** = click.
- **Geser** (Move) toggle = the pencil only moves the cursor, no click/draw.
  Turn it off to draw again.

## About pressure

Pressure depends on the pencil, not the software:

- Apple Pencil 1st gen (with adapter on iPad A16): real pressure.
- Apple Pencil USB-C / cheap styluses: no pressure, flat lines.
  The **Palsu** (fake pressure) toggle fakes it from stroke speed.
- The pressure number in the HUD should change as you press harder.

## Current limitations

- Main screen mirroring only; no second/extend display yet
  (that needs a separate virtual display driver).
- The Cintiq stream is still per-frame JPEG, not hardware H.264.
  True zero latency doesn't exist, not even on a real Wacom; over cable the
  pencil is milliseconds, the screen image coming back is tens of ms.
- No multi-monitor yet.
- Physical pencil buttons, hover, and a rear eraser can't be emulated —
  that's hardware.
- The host isn't publisher-signed; SmartScreen may appear.
- The Wi-Fi PIN changes on every host restart unless `-pin` is passed.
- Free Apple ID/SideStore: 3 active apps and 7-day refresh.

## Building it yourself

- Host: Go, plain `go build`; Windows cross-compile:
  `GOOS=windows GOARCH=amd64 go build -trimpath -ldflags='-s -w' -o TabPen.exe .`
- iPad app: SwiftUI + UIKit, bundle `com.yogaxdd.tabpen`, iOS 17+ target.
  The unsigned IPA is built automatically by GitHub Actions on every push
  (`.github/workflows/`), with Codemagic (`codemagic.yaml`) as a fallback.
  Install the result via SideStore.

## License

A personal project for learning and my own use. Feel free to fork and tinker.
