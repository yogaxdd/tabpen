package main

// Injeksi keyboard buat tombol shortcut dari iPad (undo, eraser, dll)
// lewat SendInput.

import (
	"fmt"
	"strings"
	"syscall"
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

// Wheel mengirim scroll mouse lewat SendInput. Ctrl ditahan selama
// scroll vertikal buat zoom di app gambar (Affinity, Krita, Photoshop).
func (p *winPen) Wheel(mods, dx, dy int) error {
	const (
		inputMouse       = 0
		mouseEventWheel  = 0x0800
		mouseEventHWheel = 0x01000
	)
	type mouseInput struct {
		Dx          int32
		Dy          int32
		MouseData   uint32
		DwFlags     uint32
		Time        uint32
		DwExtraInfo uintptr
	}
	type input struct {
		Type uint32
		_    uint32
		Mi   mouseInput
		_    [8]byte
	}
	var kseq []winInput
	addKey := func(code uint16, up bool) {
		var flags uint32
		if up {
			flags = keyeventfKeyUp
		}
		kseq = append(kseq, winInput{Type: inputKeyboard, Ki: keybdInput{WVk: code, DwFlags: flags}})
	}
	if mods&1 != 0 {
		addKey(vkControl, false)
	}
	if mods&2 != 0 {
		addKey(vkShift, false)
	}
	sendKeys := func() error {
		if len(kseq) == 0 {
			return nil
		}
		r, _, errno := procSendInput.Call(uintptr(len(kseq)),
			uintptr(unsafe.Pointer(&kseq[0])), unsafe.Sizeof(winInput{}))
		if int(r) != len(kseq) {
			return fmt.Errorf("SendInput key cuma %d dari %d (errno %v)", r, len(kseq), errno)
		}
		kseq = kseq[:0]
		return nil
	}
	if err := sendKeys(); err != nil {
		return err
	}
	var wheels []input
	if dy != 0 {
		wheels = append(wheels, input{Type: inputMouse, Mi: mouseInput{
			MouseData: uint32(int32(dy)), DwFlags: mouseEventWheel,
		}})
	}
	if dx != 0 {
		wheels = append(wheels, input{Type: inputMouse, Mi: mouseInput{
			MouseData: uint32(int32(dx)), DwFlags: mouseEventHWheel,
		}})
	}
	if len(wheels) > 0 {
		r, _, errno := procSendInput.Call(uintptr(len(wheels)),
			uintptr(unsafe.Pointer(&wheels[0])), unsafe.Sizeof(input{}))
		if int(r) != len(wheels) {
			return fmt.Errorf("SendInput wheel cuma %d dari %d (errno %v)", r, len(wheels), errno)
		}
	}
	if mods&2 != 0 {
		addKey(vkShift, true)
	}
	if mods&1 != 0 {
		addKey(vkControl, true)
	}
	return sendKeys()
}

// foregroundApp mengembalikan nama exe aplikasi aktif di PC, buat profil
// shortcut otomatis di iPad (Affinity/Krita/Photoshop/dll).
var (
	procGetForegroundWindow        = user32.NewProc("GetForegroundWindow")
	procGetWindowThreadProcessId   = user32.NewProc("GetWindowThreadProcessId")
	procOpenProcess                = kernel32.NewProc("OpenProcess")
	procQueryFullProcessImageNameW = kernel32.NewProc("QueryFullProcessImageNameW")
	procCloseHandle                = kernel32.NewProc("CloseHandle")
)

func foregroundApp() string {
	hwnd, _, _ := procGetForegroundWindow.Call()
	if hwnd == 0 {
		return ""
	}
	var pid uint32
	procGetWindowThreadProcessId.Call(hwnd, uintptr(unsafe.Pointer(&pid)))
	if pid == 0 {
		return ""
	}
	const processQueryLimitedInformation = 0x1000
	h, _, _ := procOpenProcess.Call(processQueryLimitedInformation, 0, uintptr(pid))
	if h == 0 {
		return ""
	}
	defer procCloseHandle.Call(h)
	buf := make([]uint16, 512)
	size := uint32(len(buf))
	r, _, _ := procQueryFullProcessImageNameW.Call(h, 0,
		uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&size)))
	if r == 0 {
		return ""
	}
	path := syscall.UTF16ToString(buf[:size])
	if i := strings.LastIndex(path, "\\"); i >= 0 {
		path = path[i+1:]
	}
	return strings.ToLower(path)
}
