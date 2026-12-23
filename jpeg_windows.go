package main

// Capture + encode JPEG cepat di Windows pakai GDI+ native.
// Encoder JPEG Go butuh ~50ms/frame di 1600px (terukur), itu biang delay
// stream Cintiq. GDI+ jauh lebih cepat. Kalau GDI+ gagal di titik mana pun,
// otomatis fallback ke jalur Go dan dicatat di log sekali.

import (
	"bytes"
	"fmt"
	"image/jpeg"
	"log"
	"sync"
	"syscall"
	"unsafe"
)

var (
	gdiplus  = syscall.NewLazyDLL("gdiplus.dll")
	ole32    = syscall.NewLazyDLL("ole32.dll")
	kernel32 = syscall.NewLazyDLL("kernel32.dll")

	procGdiplusStartup              = gdiplus.NewProc("GdiplusStartup")
	procGdipCreateBitmapFromHBITMAP = gdiplus.NewProc("GdipCreateBitmapFromHBITMAP")
	procGdipSaveImageToStream       = gdiplus.NewProc("GdipSaveImageToStream")
	procGdipDisposeImage            = gdiplus.NewProc("GdipDisposeImage")
	procCreateStreamOnHGlobal       = ole32.NewProc("CreateStreamOnHGlobal")
	procGetHGlobalFromStream        = ole32.NewProc("GetHGlobalFromStream")
	procGlobalLock                  = kernel32.NewProc("GlobalLock")
	procGlobalSize                  = kernel32.NewProc("GlobalSize")
	procGlobalUnlock                = kernel32.NewProc("GlobalUnlock")

	procStretchBlt        = gdi32.NewProc("StretchBlt")
	procSetStretchBltMode = gdi32.NewProc("SetStretchBltMode")
)

type guid struct {
	Data1 uint32
	Data2 uint16
	Data3 uint16
	Data4 [8]byte
}

var (
	clsidJPEGEncoder = guid{0x557cf401, 0x1a04, 0x11d3,
		[8]byte{0x9a, 0x73, 0x00, 0x00, 0xf8, 0x1e, 0xf3, 0x2e}}
	guidEncoderQuality = guid{0x1d5be4b5, 0xfa4a, 0x452d,
		[8]byte{0x9c, 0xdd, 0x5d, 0xb3, 0x51, 0x05, 0xe7, 0xeb}}
)

type gdiplusStartupInput struct {
	Version               uint32
	DebugEventCallback    uintptr
	SuppressBackground    int32
	SuppressExternalCodec int32
}

type encoderParameter struct {
	Guid           guid
	NumberOfValues uint32
	Type           uint32
	Value          uintptr
}

type encoderParameters struct {
	Count     uint32
	_         uint32
	Parameter [1]encoderParameter
}

var (
	gdiplusOnce   sync.Once
	gdiplusToken  uintptr
	gdiplusOK     bool
	encoderLogged sync.Once
)

func initGdiplus() bool {
	gdiplusOnce.Do(func() {
		input := gdiplusStartupInput{Version: 1}
		r, _, _ := procGdiplusStartup.Call(
			uintptr(unsafe.Pointer(&gdiplusToken)),
			uintptr(unsafe.Pointer(&input)),
			0,
		)
		gdiplusOK = r == 0
		if !gdiplusOK {
			log.Printf("GDI+ startup gagal (status %d), stream pakai encoder Go", r)
		}
	})
	return gdiplusOK
}

// CaptureJPEG menangkap layar dan langsung meng-encode JPEG,
// downscale ke maxW bila perlu.
func (c *winCapture) CaptureJPEG(maxW, quality int) ([]byte, error) {
	c.mu.Lock()
	defer c.mu.Unlock()

	w, h := c.ScreenSize()
	if err := c.ensure(w, h); err != nil {
		return nil, err
	}
	if err := c.blitLocked(w, h); err != nil {
		return nil, err
	}

	if initGdiplus() {
		data, err := c.encodeGdiplusLocked(w, h, maxW, quality)
		if err == nil {
			encoderLogged.Do(func() { log.Printf("stream encoder: GDI+ native") })
			return data, nil
		}
		encoderLogged.Do(func() {
			log.Printf("stream encoder: GDI+ gagal (%v), fallback encoder Go", err)
		})
	}

	// Fallback: jalur lama GetDIBits + jpeg Go.
	img, err := c.captureRGBALocked(w, h)
	if err != nil {
		return nil, err
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, resizeRGBA(img, maxW), &jpeg.Options{Quality: quality}); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}

func (c *winCapture) encodeGdiplusLocked(w, h, maxW, quality int) ([]byte, error) {
	srcBitmap := c.bitmap
	if maxW > 0 && w > maxW {
		scaled, err := c.scaledBitmapLocked(w, h, maxW)
		if err != nil {
			return nil, err
		}
		srcBitmap = scaled
	}

	var img uintptr
	r, _, _ := procGdipCreateBitmapFromHBITMAP.Call(
		srcBitmap, 0, uintptr(unsafe.Pointer(&img)),
	)
	if r != 0 || img == 0 {
		return nil, fmt.Errorf("GdipCreateBitmapFromHBITMAP status %d", r)
	}
	defer procGdipDisposeImage.Call(img)

	var stream uintptr
	hr, _, _ := procCreateStreamOnHGlobal.Call(0, 1, uintptr(unsafe.Pointer(&stream)))
	if hr != 0 || stream == 0 {
		return nil, fmt.Errorf("CreateStreamOnHGlobal hr 0x%x", hr)
	}
	defer releaseCOM(stream)

	q := uint32(quality)
	params := encoderParameters{Count: 1}
	params.Parameter[0] = encoderParameter{
		Guid:           guidEncoderQuality,
		NumberOfValues: 1,
		Type:           4, // EncoderParameterValueTypeLong
		Value:          uintptr(unsafe.Pointer(&q)),
	}
	r, _, _ = procGdipSaveImageToStream.Call(
		img, stream,
		uintptr(unsafe.Pointer(&clsidJPEGEncoder)),
		uintptr(unsafe.Pointer(&params)),
	)
	if r != 0 {
		return nil, fmt.Errorf("GdipSaveImageToStream status %d", r)
	}

	var hglobal uintptr
	hr, _, _ = procGetHGlobalFromStream.Call(stream, uintptr(unsafe.Pointer(&hglobal)))
	if hr != 0 || hglobal == 0 {
		return nil, fmt.Errorf("GetHGlobalFromStream hr 0x%x", hr)
	}
	size, _, _ := procGlobalSize.Call(hglobal)
	ptr, _, _ := procGlobalLock.Call(hglobal)
	if ptr == 0 || size == 0 {
		return nil, fmt.Errorf("GlobalLock gagal")
	}
	data := make([]byte, size)
	copy(data, unsafe.Slice((*byte)(unsafe.Pointer(ptr)), size))
	procGlobalUnlock.Call(hglobal)
	return data, nil
}

// scaledBitmapLocked membuat bitmap hasil StretchBlt selebar maxW.
// Bitmap di-cache per ukuran target.
func (c *winCapture) scaledBitmapLocked(w, h, maxW int) (uintptr, error) {
	dw := maxW
	dh := h * dw / w
	if dh < 1 {
		dh = 1
	}
	if c.scaledBitmap == 0 || c.scaledW != dw || c.scaledH != dh {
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
		dc, _, errno := procCreateCompatibleDC.Call(c.screenDC)
		if dc == 0 {
			return 0, fmt.Errorf("CreateCompatibleDC (scaled) gagal (errno %v)", errno)
		}
		bmp, _, errno := procCreateCompatibleBitmap.Call(c.screenDC, uintptr(dw), uintptr(dh))
		if bmp == 0 {
			procDeleteDC.Call(dc)
			return 0, fmt.Errorf("CreateCompatibleBitmap (scaled) gagal (errno %v)", errno)
		}
		old, _, _ := procSelectObject.Call(dc, bmp)
		c.scaledDC, c.scaledBitmap, c.scaledOld = dc, bmp, old
		c.scaledW, c.scaledH = dw, dh
	}
	const halftone = 4
	procSetStretchBltMode.Call(c.scaledDC, halftone)
	const srcCopy = 0x00CC0020
	r, _, errno := procStretchBlt.Call(
		c.scaledDC, 0, 0, uintptr(dw), uintptr(dh),
		c.memDC, 0, 0, uintptr(w), uintptr(h), srcCopy,
	)
	if r == 0 {
		return 0, fmt.Errorf("StretchBlt gagal (errno %v)", errno)
	}
	return c.scaledBitmap, nil
}

func releaseCOM(obj uintptr) {
	if obj == 0 {
		return
	}
	vtable := *(*uintptr)(unsafe.Pointer(obj))
	release := *(*uintptr)(unsafe.Pointer(vtable + 2*unsafe.Sizeof(uintptr(0))))
	syscall.SyscallN(release, obj)
}
