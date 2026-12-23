package main

// Windows backend: synthetic pen injection (Windows Ink) + GDI screen capture.
// Stdlib only, via LazyDLL so the .exe has zero dependencies.

import (
	"fmt"
	"image"
	"math"
	"sync"
	"syscall"
	"unsafe"
)

var (
	user32 = syscall.NewLazyDLL("user32.dll")
	gdi32  = syscall.NewLazyDLL("gdi32.dll")

	procCreateSyntheticPointerDevice  = user32.NewProc("CreateSyntheticPointerDevice")
	procInjectSyntheticPointerInput   = user32.NewProc("InjectSyntheticPointerInput")
	procDestroySyntheticPointerDevice = user32.NewProc("DestroySyntheticPointerDevice")
	procSetProcessDpiAwarenessContext = user32.NewProc("SetProcessDpiAwarenessContext")
	procSetProcessDPIAware            = user32.NewProc("SetProcessDPIAware")
	procGetSystemMetrics              = user32.NewProc("GetSystemMetrics")
	procGetDC                         = user32.NewProc("GetDC")
	procReleaseDC                     = user32.NewProc("ReleaseDC")
	procGetCursorInfo                 = user32.NewProc("GetCursorInfo")
	procDrawIconEx                    = user32.NewProc("DrawIconEx")
	procGetIconInfo                   = user32.NewProc("GetIconInfo")

	procCreateCompatibleDC     = gdi32.NewProc("CreateCompatibleDC")
	procCreateCompatibleBitmap = gdi32.NewProc("CreateCompatibleBitmap")
	procSelectObject           = gdi32.NewProc("SelectObject")
	procBitBlt                 = gdi32.NewProc("BitBlt")
	procGetDIBits              = gdi32.NewProc("GetDIBits")
	procDeleteObject           = gdi32.NewProc("DeleteObject")
	procDeleteDC               = gdi32.NewProc("DeleteDC")
)

const (
	ptPen = 3 // PT_PEN

	pointerFlagNew         = 0x00000001
	pointerFlagInRange     = 0x00000002
	pointerFlagInContact   = 0x00000004
	pointerFlagFirstButton = 0x00000010
	pointerFlagPrimary     = 0x00002000
	pointerFlagCanceled    = 0x00008000
	pointerFlagDown        = 0x00010000
	pointerFlagUpdate      = 0x00020000
	pointerFlagUp          = 0x00040000

	penFlagEraser = 0x00000004 // PEN_FLAG_ERASER

	penMaskPressure = 0x00000001
	penMaskTiltX    = 0x00000004
	penMaskTiltY    = 0x00000008

	pointerChangeNone            = 0
	pointerChangeFirstButtonDown = 1
	pointerChangeFirstButtonUp   = 2

	pointerFeedbackNone = 3 // POINTER_FEEDBACK_NONE
)

type winPoint struct{ X, Y int32 }

// POINTER_INFO (x64 layout, 96 bytes)
type pointerInfo struct {
	PointerType      uint32
	PointerId        uint32
	FrameId          uint32
	PointerFlags     uint32
	SourceDevice     uintptr
	HwndTarget       uintptr
	PtPixelLocation  winPoint
	PtHimetric       winPoint
	PtPixelRaw       winPoint
	PtHimetricRaw    winPoint
	DwTime           uint32
	HistoryCount     uint32
	InputData        int32
	DwKeyStates      uint32
	PerformanceCount uint64
	ButtonChangeType uint32
}

// POINTER_PEN_INFO
type pointerPenInfo struct {
	PointerInfo pointerInfo
	PenFlags    uint32
	PenMask     uint32
	Pressure    uint32
	Rotation    uint32
	TiltX       int32
	TiltY       int32
}

// POINTER_TYPE_INFO (union, pen variant)
type pointerTypeInfo struct {
	Type uint32
	_    uint32 // padding to 8-byte alignment
	Pen  pointerPenInfo
}

type winPen struct {
	device uintptr
	mu     sync.Mutex
	down   bool
	frame  uint32
}

func newPlatform() (PenBackend, Capturer, error) {
	// Physical pixels everywhere, so pen coords match capture coords
	// even when Windows display scaling is 125%/150%.
	// DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4
	if r, _, _ := procSetProcessDpiAwarenessContext.Call(uintptr(^uintptr(3))); r == 0 {
		procSetProcessDPIAware.Call()
	}

	dev, _, errno := procCreateSyntheticPointerDevice.Call(ptPen, 1, pointerFeedbackNone)
	if dev == 0 {
		return nil, nil, fmt.Errorf("CreateSyntheticPointerDevice gagal (errno %v) — butuh Windows 10 1809+ / Windows 11", errno)
	}
	pen := &winPen{device: dev}
	cap := &winCapture{}
	return pen, cap, nil
}

func (p *winPen) Close() {
	if p.device != 0 {
		procDestroySyntheticPointerDevice.Call(p.device)
		p.device = 0
	}
}

func (p *winPen) Inject(ev PenEvent, screenW, screenH int) error {
	p.mu.Lock()
	defer p.mu.Unlock()

	switch ev.Phase {
	case 1: // down
		if p.down {
			if err := p.injectLocked(ev, 3, screenW, screenH); err != nil {
				return err
			}
		}
		if err := p.injectLocked(ev, 1, screenW, screenH); err != nil {
			return err
		}
		p.down = true
	case 2: // move while touching
		if !p.down {
			if err := p.injectLocked(ev, 1, screenW, screenH); err != nil {
				return err
			}
			p.down = true
			return nil
		}
		return p.injectLocked(ev, 2, screenW, screenH)
	case 3, 4: // up / cancel
		if !p.down {
			return nil
		}
		err := p.injectLocked(ev, ev.Phase, screenW, screenH)
		p.down = false
		return err
	default: // hover
		if p.down {
			return p.injectLocked(ev, 2, screenW, screenH)
		}
		return p.injectLocked(ev, 0, screenW, screenH)
	}
	return nil
}

func (p *winPen) injectLocked(ev PenEvent, phase, screenW, screenH int) error {
	x := int32(math.Round(clamp01(ev.X) * float64(screenW-1)))
	y := int32(math.Round(clamp01(ev.Y) * float64(screenH-1)))

	var flags uint32
	var buttonChange uint32 = pointerChangeNone
	pressure := uint32(0)

	switch phase {
	case 1: // down
		flags = pointerFlagDown | pointerFlagInRange | pointerFlagInContact |
			pointerFlagFirstButton | pointerFlagPrimary | pointerFlagNew
		buttonChange = pointerChangeFirstButtonDown
		pressure = pressure1024(ev.P)
	case 2: // move in contact
		flags = pointerFlagUpdate | pointerFlagInRange | pointerFlagInContact |
			pointerFlagFirstButton | pointerFlagPrimary
		pressure = pressure1024(ev.P)
	case 3: // up
		flags = pointerFlagUp | pointerFlagPrimary
		buttonChange = pointerChangeFirstButtonUp
	case 4: // cancel
		flags = pointerFlagUp | pointerFlagCanceled | pointerFlagPrimary
		buttonChange = pointerChangeFirstButtonUp
	default: // hover
		flags = pointerFlagUpdate | pointerFlagInRange | pointerFlagPrimary
	}

	p.frame++
	var penFlags uint32
	if ev.Btn&1 != 0 {
		penFlags |= penFlagEraser
	}

	info := pointerTypeInfo{
		Type: ptPen,
		Pen: pointerPenInfo{
			PointerInfo: pointerInfo{
				PointerType:      ptPen,
				PointerId:        1,
				FrameId:          p.frame,
				PointerFlags:     flags,
				PtPixelLocation:  winPoint{X: x, Y: y},
				PtHimetric:       winPoint{X: x, Y: y},
				PtPixelRaw:       winPoint{X: x, Y: y},
				PtHimetricRaw:    winPoint{X: x, Y: y},
				ButtonChangeType: buttonChange,
			},
			PenFlags: penFlags,
			PenMask:  penMaskPressure | penMaskTiltX | penMaskTiltY,
			Pressure: pressure,
			TiltX:    int32(math.Round(clampRange(ev.TX, -90, 90))),
			TiltY:    int32(math.Round(clampRange(ev.TY, -90, 90))),
		},
	}

	r, _, errno := procInjectSyntheticPointerInput.Call(
		p.device,
		uintptr(unsafe.Pointer(&info)),
		1,
	)
	if r == 0 {
		return fmt.Errorf("InjectSyntheticPointerInput gagal (errno %v)", errno)
	}
	return nil
}

func pressure1024(p float64) uint32 {
	if p <= 0 {
		p = 0.5 // stylus tanpa pressure: Safari bisa kirim 0, jangan sampai garis hilang
	}
	v := uint32(math.Round(clamp01(p) * 1024))
	if v < 1 {
		v = 1
	}
	if v > 1024 {
		v = 1024
	}
	return v
}

// ---- Screen capture (GDI BitBlt, primary monitor) ----

type bitmapInfoHeader struct {
	Size          uint32
	Width         int32
	Height        int32
	Planes        uint16
	BitCount      uint16
	Compression   uint32
	SizeImage     uint32
	XPelsPerMeter int32
	YPelsPerMeter int32
	ClrUsed       uint32
	ClrImportant  uint32
}

type bitmapInfo struct {
	Header bitmapInfoHeader
	Colors [1]uint32
}

type cursorInfo struct {
	CbSize      uint32
	Flags       uint32
	HCursor     uintptr
	PtScreenPos winPoint
}

type iconInfo struct {
	FIcon    int32
	XHotspot uint32
	YHotspot uint32
	HbmMask  uintptr
	HbmColor uintptr
}

type winCapture struct {
	mu        sync.Mutex
	screenDC  uintptr
	memDC     uintptr
	bitmap    uintptr
	oldBitmap uintptr
	w, h      int
	buf       []byte

	scaledDC     uintptr
	scaledBitmap uintptr
	scaledOld    uintptr
	scaledW      int
	scaledH      int
}

func (c *winCapture) ScreenSize() (int, int) {
	w, _, _ := procGetSystemMetrics.Call(0) // SM_CXSCREEN
	h, _, _ := procGetSystemMetrics.Call(1) // SM_CYSCREEN
	if w == 0 || h == 0 {
		return 1920, 1080
	}
	return int(w), int(h)
}

func (c *winCapture) ensure(w, h int) error {
	if c.memDC != 0 && c.w == w && c.h == h {
		return nil
	}
	c.releaseLocked()

	screenDC, _, errno := procGetDC.Call(0)
	if screenDC == 0 {
		return fmt.Errorf("GetDC gagal (errno %v)", errno)
	}
	memDC, _, errno := procCreateCompatibleDC.Call(screenDC)
	if memDC == 0 {
		procReleaseDC.Call(0, screenDC)
		return fmt.Errorf("CreateCompatibleDC gagal (errno %v)", errno)
	}
	bitmap, _, errno := procCreateCompatibleBitmap.Call(screenDC, uintptr(w), uintptr(h))
	if bitmap == 0 {
		procDeleteDC.Call(memDC)
		procReleaseDC.Call(0, screenDC)
		return fmt.Errorf("CreateCompatibleBitmap gagal (errno %v)", errno)
	}
	old, _, _ := procSelectObject.Call(memDC, bitmap)

	c.screenDC, c.memDC, c.bitmap, c.oldBitmap = screenDC, memDC, bitmap, old
	c.w, c.h = w, h
	c.buf = make([]byte, w*h*4)
	return nil
}

func (c *winCapture) releaseLocked() {
	if c.scaledDC != 0 {
		if c.scaledOld != 0 {
			procSelectObject.Call(c.scaledDC, c.scaledOld)
		}
		procDeleteDC.Call(c.scaledDC)
		c.scaledDC = 0
	}
	if c.scaledBitmap != 0 {
		procDeleteObject.Call(c.scaledBitmap)
		c.scaledBitmap = 0
	}
	c.scaledW, c.scaledH = 0, 0
	if c.memDC != 0 {
		if c.oldBitmap != 0 {
			procSelectObject.Call(c.memDC, c.oldBitmap)
		}
		procDeleteDC.Call(c.memDC)
		c.memDC = 0
	}
	if c.bitmap != 0 {
		procDeleteObject.Call(c.bitmap)
		c.bitmap = 0
	}
	if c.screenDC != 0 {
		procReleaseDC.Call(0, c.screenDC)
		c.screenDC = 0
	}
	c.w, c.h = 0, 0
}

func (c *winCapture) Close() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.releaseLocked()
}

func (c *winCapture) Capture(maxW int) (*image.RGBA, error) {
	c.mu.Lock()
	defer c.mu.Unlock()

	w, h := c.ScreenSize()
	if err := c.ensure(w, h); err != nil {
		return nil, err
	}
	if err := c.blitLocked(w, h); err != nil {
		return nil, err
	}
	img, err := c.captureRGBALocked(w, h)
	if err != nil {
		return nil, err
	}
	return resizeRGBA(img, maxW), nil
}

// blitLocked menyalin layar utama ke bitmap capture + menggambar kursor.
func (c *winCapture) blitLocked(w, h int) error {
	const srcCopyCaptureBlt = 0x00CC0020 | 0x40000000 // SRCCOPY | CAPTUREBLT
	r, _, errno := procBitBlt.Call(
		c.memDC, 0, 0, uintptr(w), uintptr(h),
		c.screenDC, 0, 0, srcCopyCaptureBlt,
	)
	if r == 0 {
		return fmt.Errorf("BitBlt gagal (errno %v)", errno)
	}
	c.drawCursorLocked()
	return nil
}

// captureRGBALocked membaca bitmap capture jadi RGBA (sesudah blitLocked).
func (c *winCapture) captureRGBALocked(w, h int) (*image.RGBA, error) {
	bmi := bitmapInfo{Header: bitmapInfoHeader{
		Size:     40,
		Width:    int32(w),
		Height:   -int32(h), // top-down
		Planes:   1,
		BitCount: 32,
	}}
	lines, _, errno := procGetDIBits.Call(
		c.memDC, c.bitmap, 0, uintptr(h),
		uintptr(unsafe.Pointer(&c.buf[0])),
		uintptr(unsafe.Pointer(&bmi)),
		0, // DIB_RGB_COLORS
	)
	if lines == 0 {
		return nil, fmt.Errorf("GetDIBits gagal (errno %v)", errno)
	}
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	// GDI gives BGRA, Go wants RGBA.
	for i := 0; i+3 < len(c.buf); i += 4 {
		img.Pix[i+0] = c.buf[i+2]
		img.Pix[i+1] = c.buf[i+1]
		img.Pix[i+2] = c.buf[i+0]
		img.Pix[i+3] = 255
	}
	return img, nil
}

func (c *winCapture) drawCursorLocked() {
	var ci cursorInfo
	ci.CbSize = uint32(unsafe.Sizeof(ci))
	r, _, _ := procGetCursorInfo.Call(uintptr(unsafe.Pointer(&ci)))
	if r == 0 || ci.Flags&0x00000001 == 0 || ci.HCursor == 0 { // CURSOR_SHOWING
		return
	}
	var ii iconInfo
	hotX, hotY := int32(0), int32(0)
	if r, _, _ := procGetIconInfo.Call(ci.HCursor, uintptr(unsafe.Pointer(&ii))); r != 0 {
		hotX = int32(ii.XHotspot)
		hotY = int32(ii.YHotspot)
		if ii.HbmMask != 0 {
			procDeleteObject.Call(ii.HbmMask)
		}
		if ii.HbmColor != 0 {
			procDeleteObject.Call(ii.HbmColor)
		}
	}
	const diNormal = 0x0003
	procDrawIconEx.Call(
		c.memDC,
		uintptr(ci.PtScreenPos.X-hotX),
		uintptr(ci.PtScreenPos.Y-hotY),
		ci.HCursor, 0, 0, 0, 0, diNormal,
	)
}
