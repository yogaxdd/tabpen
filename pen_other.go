//go:build !windows

package main

// Stub backend for developing/testing TabPen on Linux/macOS.
// Pen events are logged, capture returns an animated test pattern.

import (
	"image"
	"image/color"
	"log"
	"sync"
	"time"
)

type stubPen struct {
	mu    sync.Mutex
	count int
}

func (p *stubPen) Inject(ev PenEvent, screenW, screenH int) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.count++
	if ev.Phase == 1 || ev.Phase == 3 || p.count%50 == 0 {
		log.Printf("[stub pen] phase=%d x=%.3f y=%.3f p=%.2f tilt=%.0f,%.0f btn=%d",
			ev.Phase, ev.X, ev.Y, ev.P, ev.TX, ev.TY, ev.Btn)
	}
	return nil
}

func (p *stubPen) Key(mods, vk, action int) error {
	log.Printf("[stub key] mods=%d vk=0x%02X action=%d", mods, vk, action)
	return nil
}

func (p *stubPen) Wheel(mods, dx, dy int) error {
	log.Printf("[stub wheel] mods=%d dx=%d dy=%d", mods, dx, dy)
	return nil
}

func (p *stubPen) Close() {}

type stubCapture struct{}

func (c *stubCapture) ScreenSize() (int, int) { return 1920, 1080 }
func (c *stubCapture) Close()                 {}

func (c *stubCapture) Capture(maxW int) (*image.RGBA, error) {
	w, h := c.ScreenSize()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			img.SetRGBA(x, y, color.RGBA{
				R: uint8(x * 255 / w),
				G: uint8(y * 255 / h),
				B: 90, A: 255,
			})
		}
	}
	// Moving white box so you can see the stream is alive.
	t := time.Now().UnixMilli()
	bx := int(t/10) % (w - 200)
	for y := h/2 - 60; y < h/2+60; y++ {
		for x := bx; x < bx+200; x++ {
			img.SetRGBA(x, y, color.RGBA{255, 255, 255, 255})
		}
	}
	return resizeRGBA(img, maxW), nil
}

func newPlatform() (PenBackend, Capturer, error) {
	log.Printf("PERINGATAN: ini build non-Windows, pen cuma di-log dan layar adalah pola tes.")
	return &stubPen{}, &stubCapture{}, nil
}

func foregroundApp() string { return "" }
