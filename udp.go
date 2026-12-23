package main

// Jalur app native iPad: UDP biner buat data pencil (latency jauh lebih
// kecil daripada WebSocket JSON di Safari) + discovery broadcast biar
// iPad nemu PC sendiri tanpa ketik IP.
//
// Protokol (semua little-endian):
//   Discovery: host broadcast "TABPEN1|<port>|<W>x<H>|<hostname>" ke UDP 8788
//              tiap detik, dan menjawab query "TABPEN?" dengan payload sama.
//   Pen UDP (port sama dengan TCP):
//     'H' + PIN ascii            -> hello, host balas welcome
//     'W' + session u32 + W u16 + H u16 + tokenLen u8 + token
//     'P' + session u32 + seq u32 + count u8 + count*10 byte sampel
//         sampel: phase u8, x u16, y u16, p u16, tiltX i8, tiltY i8, btn u8
//         (x/y/p diskala 0..65535)
//     'I' + session u32 + ts u64 -> ping, host balas 'O' + ts u64
//     'B' + session u32          -> bye

import (
	"crypto/rand"
	"encoding/binary"
	"fmt"
	"log"
	"net"
	"os"
	"strings"
	"time"
)

const discoveryPort = 8788

func (s *server) discoveryPayload() []byte {
	sw, sh := s.cap.ScreenSize()
	host, _ := os.Hostname()
	host = strings.ReplaceAll(host, "|", " ")
	return []byte(fmt.Sprintf("TABPEN1|%d|%dx%d|%s", s.port, sw, sh, host))
}

func (s *server) discoveryLoop() {
	conn, err := net.ListenPacket("udp4", fmt.Sprintf(":%d", discoveryPort))
	if err != nil {
		log.Printf("discovery UDP tidak bisa jalan: %v (app iPad harus masukin IP manual)", err)
		return
	}
	defer conn.Close()

	// Jawab query "TABPEN?" dari iPad.
	go func() {
		buf := make([]byte, 512)
		for {
			n, addr, err := conn.ReadFrom(buf)
			if err != nil {
				return
			}
			if strings.HasPrefix(string(buf[:n]), "TABPEN?") {
				_, _ = conn.WriteTo(s.discoveryPayload(), addr)
			}
		}
	}()

	// Beacon broadcast tiap detik.
	bcast := &net.UDPAddr{IP: net.IPv4bcast, Port: discoveryPort}
	for {
		_, _ = conn.WriteTo(s.discoveryPayload(), bcast)
		time.Sleep(time.Second)
	}
}

func (s *server) serveUDP() {
	conn, err := net.ListenPacket("udp4", fmt.Sprintf(":%d", s.port))
	if err != nil {
		log.Printf("UDP pen tidak bisa jalan di port %d: %v", s.port, err)
		return
	}
	defer conn.Close()
	log.Printf("UDP pen (app native) siap di port %d", s.port)

	sw, sh := s.cap.ScreenSize()
	buf := make([]byte, 8192)
	for {
		n, addr, err := conn.ReadFrom(buf)
		if err != nil {
			log.Printf("UDP pen berhenti: %v", err)
			return
		}
		if n < 1 {
			continue
		}
		pkt := make([]byte, n)
		copy(pkt, buf[:n])
		udpAddr, _ := addr.(*net.UDPAddr)
		ip := ""
		if udpAddr != nil {
			ip = udpAddr.IP.String()
		}
		s.handleUDP(pkt, ip, sw, sh, func(resp []byte) {
			_, _ = conn.WriteTo(resp, addr)
		})
	}
}

func (s *server) handleUDP(pkt []byte, ip string, sw, sh int, reply func([]byte)) {
	n := len(pkt)
	switch pkt[0] {
	case 'H': // hello + PIN
		pin := strings.TrimSpace(string(pkt[1:]))
		if pin != s.pin {
			log.Printf("app iPad dari %s PIN salah", ip)
			reply([]byte{'X'}) // PIN salah
			return
		}
		var b [4]byte
		_, _ = rand.Read(b[:])
		session := binary.LittleEndian.Uint32(b[:])
		s.sessMu.Lock()
		s.sessions[session] = ip
		s.sessMu.Unlock()
		log.Printf("app iPad terhubung (UDP) dari %s", ip)

		resp := make([]byte, 0, 10+len(s.token))
		resp = append(resp, 'W')
		resp = binary.LittleEndian.AppendUint32(resp, session)
		resp = binary.LittleEndian.AppendUint16(resp, uint16(sw))
		resp = binary.LittleEndian.AppendUint16(resp, uint16(sh))
		resp = append(resp, byte(len(s.token)))
		resp = append(resp, s.token...)
		reply(resp)

	case 'P': // pen samples
		if n < 10 {
			return
		}
		session := binary.LittleEndian.Uint32(pkt[1:5])
		if !s.sessionOK(session, ip) {
			return
		}
		count := int(pkt[9])
		off := 10
		for i := 0; i < count && off+10 <= n; i++ {
			s.injectEvent(parseSampleBytes(pkt[off:off+10]), sw, sh)
			off += 10
		}

	case 'I': // ping
		if n < 13 {
			return
		}
		session := binary.LittleEndian.Uint32(pkt[1:5])
		if !s.sessionOK(session, ip) {
			return
		}
		resp := append([]byte{'O'}, pkt[5:13]...)
		reply(resp)

	case 'B': // bye
		if n < 5 {
			return
		}
		session := binary.LittleEndian.Uint32(pkt[1:5])
		s.sessMu.Lock()
		delete(s.sessions, session)
		s.sessMu.Unlock()
		log.Printf("app iPad putus (UDP) dari %s", ip)
	}
}

func (s *server) sessionOK(session uint32, ip string) bool {
	s.sessMu.Lock()
	defer s.sessMu.Unlock()
	owner, ok := s.sessions[session]
	return ok && owner == ip
}

// parseSampleBytes mem-parse satu sampel pencil 10 byte:
// phase u8, x u16, y u16, p u16, tiltX i8, tiltY i8, btn u8 (x/y/p 0..65535).
func parseSampleBytes(samp []byte) PenEvent {
	return PenEvent{
		Phase: int(samp[0]),
		X:     float64(binary.LittleEndian.Uint16(samp[1:3])) / 65535,
		Y:     float64(binary.LittleEndian.Uint16(samp[3:5])) / 65535,
		P:     float64(binary.LittleEndian.Uint16(samp[5:7])) / 65535,
		TX:    float64(int8(samp[7])),
		TY:    float64(int8(samp[8])),
		Btn:   int(samp[9]),
	}
}
