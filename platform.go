package main

import (
	"image"
	"math"
)

// PenEvent is one pencil sample coming from the iPad.
// Phase: 0=hover, 1=down, 2=move while touching, 3=up, 4=cancel.
// X,Y are normalized 0..1 across the target screen.
// P is pressure 0..1, TX/TY are tilt in degrees (-90..90).
// Btn bit 0 = eraser end.
type PenEvent struct {
	Phase int
	X, Y  float64
	P     float64
	TX    float64
	TY    float64
	Btn   int
}

type PenBackend interface {
	Inject(ev PenEvent, screenW, screenH int) error
	// Key menekan virtual-key vk dengan modifier mods
	// (bit0=Ctrl, bit1=Shift, bit2=Alt). action: 0=tap, 1=down, 2=up.
	Key(mods, vk, action int) error
	// Wheel mengirim scroll mouse: dy vertikal, dx horizontal,
	// mods bit0=Ctrl (zoom), bit1=Shift.
	Wheel(mods, dx, dy int) error
	Close()
}

type Capturer interface {
	// Capture returns the primary screen, downscaled to at most maxW wide.
	Capture(maxW int) (*image.RGBA, error)
	ScreenSize() (int, int)
	Close()
}

func clamp01(v float64) float64 {
	if v < 0 {
		return 0
	}
	if v > 1 {
		return 1
	}
	return v
}

func clampRange(v, lo, hi float64) float64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// resizeRGBA downscales src to maxW wide (keeping aspect).
// Nearest-neighbor on purpose: stream Cintiq mengejar latency, bukan
// kualitas teks. Bilinear di 1280x720 makan belasan ms per frame di CPU
// dan bikin gambar terasa berat pas nulis cepat.
// If src is already narrow enough it returns a copy, so callers can use
// the result after releasing any capture lock.
func resizeRGBA(src *image.RGBA, maxW int) *image.RGBA {
	sw := src.Bounds().Dx()
	sh := src.Bounds().Dy()
	if maxW <= 0 || sw <= maxW {
		out := image.NewRGBA(image.Rect(0, 0, sw, sh))
		copy(out.Pix, src.Pix)
		out.Stride = sw * 4
		return out
	}
	dw := maxW
	dh := int(math.Round(float64(sh) * float64(dw) / float64(sw)))
	if dh < 1 {
		dh = 1
	}
	out := image.NewRGBA(image.Rect(0, 0, dw, dh))
	for y := 0; y < dh; y++ {
		sy := y * sh / dh
		srow := sy * src.Stride
		drow := y * out.Stride
		for x := 0; x < dw; x++ {
			sx := x * sw / dw
			si := srow + sx*4
			di := drow + x*4
			copy(out.Pix[di:di+4], src.Pix[si:si+4])
		}
	}
	return out
}
