package main

import (
	"encoding/binary"
	"testing"
)

type fakePen struct{ events []PenEvent }

func (f *fakePen) Inject(ev PenEvent, w, h int) error {
	f.events = append(f.events, ev)
	return nil
}
func (f *fakePen) Key(mods, vk, action int) error { return nil }
func (f *fakePen) Wheel(mods, dx, dy int) error   { return nil }
func (f *fakePen) Close()                         {}

func TestUDPProtocol(t *testing.T) {
	pen := &fakePen{}
	s := &server{
		token: "testtoken", pin: "1234", port: 8787,
		pen: pen, cap: &stubCapture{}, sessions: map[uint32]string{},
	}
	var replies [][]byte
	reply := func(b []byte) { replies = append(replies, append([]byte{}, b...)) }
	ip := "192.168.1.50"

	// PIN salah ditolak
	s.handleUDP([]byte("H9999"), ip, 1920, 1080, reply)
	if len(replies) != 1 || replies[0][0] != 'X' {
		t.Fatalf("PIN salah harusnya dibalas X, dapat %v", replies)
	}

	// Hello benar -> welcome berisi session, ukuran layar, token
	s.handleUDP([]byte("H1234"), ip, 1920, 1080, reply)
	w := replies[1]
	if w[0] != 'W' {
		t.Fatalf("welcome harusnya W, dapat %q", w[0])
	}
	session := binary.LittleEndian.Uint32(w[1:5])
	if binary.LittleEndian.Uint16(w[5:7]) != 1920 || binary.LittleEndian.Uint16(w[7:9]) != 1080 {
		t.Fatalf("ukuran layar di welcome salah: %v", w)
	}
	if tok := string(w[10 : 10+int(w[9])]); tok != "testtoken" {
		t.Fatalf("token di welcome salah: %q", tok)
	}

	// Paket pen down+move+up
	samp := func(phase byte, x, y, p float64) []byte {
		b := make([]byte, 10)
		b[0] = phase
		binary.LittleEndian.PutUint16(b[1:3], uint16(x*65535))
		binary.LittleEndian.PutUint16(b[3:5], uint16(y*65535))
		binary.LittleEndian.PutUint16(b[5:7], uint16(p*65535))
		b[7] = 5
		neg := int8(-5)
		b[8] = byte(neg)
		return b
	}
	pkt := []byte{'P'}
	pkt = binary.LittleEndian.AppendUint32(pkt, session)
	pkt = binary.LittleEndian.AppendUint32(pkt, 1) // seq
	pkt = append(pkt, 3)                           // count
	pkt = append(pkt, samp(1, 0.5, 0.5, 0.8)...)
	pkt = append(pkt, samp(2, 0.51, 0.52, 0.6)...)
	pkt = append(pkt, samp(3, 0.51, 0.52, 0)...)
	s.handleUDP(pkt, ip, 1920, 1080, reply)
	if len(pen.events) != 3 {
		t.Fatalf("harusnya 3 event pen, dapat %d", len(pen.events))
	}
	if pen.events[0].Phase != 1 || pen.events[0].P < 0.79 || pen.events[0].TX != 5 || pen.events[0].TY != -5 {
		t.Fatalf("event pertama salah: %+v", pen.events[0])
	}

	// Sesi palsu / IP lain diabaikan
	pkt2 := []byte{'P'}
	pkt2 = binary.LittleEndian.AppendUint32(pkt2, 999999)
	pkt2 = binary.LittleEndian.AppendUint32(pkt2, 2)
	pkt2 = append(pkt2, 1)
	pkt2 = append(pkt2, samp(1, 0.1, 0.1, 0.5)...)
	s.handleUDP(pkt2, ip, 1920, 1080, reply)
	s.handleUDP(pkt, "192.168.1.99", 1920, 1080, reply)
	if len(pen.events) != 3 {
		t.Fatalf("sesi palsu/IP lain harusnya diabaikan, event jadi %d", len(pen.events))
	}

	// Ping -> pong dengan ts yang sama
	ping := []byte{'I'}
	ping = binary.LittleEndian.AppendUint32(ping, session)
	ping = binary.LittleEndian.AppendUint64(ping, 424242)
	s.handleUDP(ping, ip, 1920, 1080, reply)
	last := replies[len(replies)-1]
	if last[0] != 'O' || binary.LittleEndian.Uint64(last[1:9]) != 424242 {
		t.Fatalf("pong salah: %v", last)
	}
}
