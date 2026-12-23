package main

// Injeksi keyboard buat tombol shortcut dari iPad (undo, eraser, dll)
// lewat SendInput.

import (
	"fmt"
	"unsafe"
)

var procSendInput = user32.NewProc("SendInput")

const (
	inputKeyboard  = 1
	keyeventfKeyUp = 0x0002

	vkControl = 0x11
	vkShift   = 0x10
	vkMenu    = 0x12 // Alt
)

// INPUT struct x64: type u32 + padding + union 32 byte (MOUSEINPUT terbesar).
type winInput struct {
	Type uint32
	_    uint32
	Ki   keybdInput
	_    [8]byte // padding union sampai 40 byte total
}

type keybdInput struct {
	WVk         uint16
	WScan       uint16
	DwFlags     uint32
	Time        uint32
	DwExtraInfo uintptr
}

// Key menekan tombol virtual-key vk dengan modifier mods
// (bit0=Ctrl, bit1=Shift, bit2=Alt). action: 0=tap, 1=tahan (down), 2=lepas (up).
func (p *winPen) Key(mods, vk, action int) error {
	var seq []winInput
	add := func(code uint16, up bool) {
		var flags uint32
		if up {
			flags = keyeventfKeyUp
		}
		seq = append(seq, winInput{
			Type: inputKeyboard,
			Ki:   keybdInput{WVk: code, DwFlags: flags},
		})
	}
	modCodes := []struct {
		bit  int
		code uint16
	}{{1, vkControl}, {2, vkShift}, {4, vkMenu}}

	switch action {
	case 1: // tahan
		for _, m := range modCodes {
			if mods&m.bit != 0 {
				add(m.code, false)
			}
		}
		add(uint16(vk), false)
	case 2: // lepas
		add(uint16(vk), true)
		for i := len(modCodes) - 1; i >= 0; i-- {
			if mods&modCodes[i].bit != 0 {
				add(modCodes[i].code, true)
			}
		}
	default: // tap
		for _, m := range modCodes {
			if mods&m.bit != 0 {
				add(m.code, false)
			}
		}
		add(uint16(vk), false)
		add(uint16(vk), true)
		for i := len(modCodes) - 1; i >= 0; i-- {
			if mods&modCodes[i].bit != 0 {
				add(modCodes[i].code, true)
			}
		}
	}

	r, _, errno := procSendInput.Call(
		uintptr(len(seq)),
		uintptr(unsafe.Pointer(&seq[0])),
		unsafe.Sizeof(winInput{}),
	)
	if int(r) != len(seq) {
		return fmt.Errorf("SendInput cuma mengirim %d dari %d (errno %v)", r, len(seq), errno)
	}
	return nil
}
