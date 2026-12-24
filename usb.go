package main

// Sesi USB: host nyambung ke app TabPen di iPad lewat tunnel usbmux.
// Dua koneksi terpisah biar frame video tidak ngeblokir data pencil:
//   port 18789 di iPad: kontrol + pencil (frame [len u16][payload])
//   port 18790 di iPad: stream layar   (frame [len u32][jpeg])
//
// Payload kontrol/pencil:
//   host -> iPad: 'W' + screenW u16 + screenH u16        (welcome)
//   host -> iPad: 'O' + ts u64                           (pong)
//   host -> iPad: 'A' + nama exe aktif                   (profil aplikasi)
//   iPad -> host: 'P' + count u8 + count*10 byte sampel  (pencil)
//   iPad -> host: 'I' + ts u64                           (ping)
//   iPad -> host: 'M' + mode u8 (0=Intuos, 1=Cintiq)     (stream on/off)

import (
	"encoding/binary"
	"fmt"
	"io"
	"log"
	"net"
	"strconv"
	"sync"
	"sync/atomic"
	"time"
)

const (
	usbPenPort    = 18789
	usbStreamPort = 18790
)

type usbState struct {
	deviceID atomic.Int32 // 0 = tidak ada iPad USB
}

func (s *server) usbLoop() {
	state := &usbState{}
	go state.watchDevices()

	log.Printf("USB: menunggu iPad dicolok kabel (app TabPen harus kebuka di iPad)")
	for {
		id := state.deviceID.Load()
		if id == 0 {
			time.Sleep(500 * time.Millisecond)
			continue
		}
		err := s.runUSBSession(int(id))
		if err != nil {
			log.Printf("USB: %v (coba lagi 2 detik; pastikan app TabPen kebuka di iPad)", err)
		}
		time.Sleep(2 * time.Second)
	}
}

// watchDevices mendengarkan event Attached/Detached dari usbmuxd selamanya.
func (st *usbState) watchDevices() {
	hintShown := false
	for {
		err := listenDevices(func(msg map[string]string) {
			id, _ := strconv.Atoi(msg["DeviceID"])
			switch msg["MessageType"] {
			case "Attached":
				if msg["Properties.ConnectionType"] == "USB" && id != 0 {
					st.deviceID.Store(int32(id))
					log.Printf("USB: iPad terdeteksi dicolok (device %d)", id)
				}
			case "Detached":
				if int(st.deviceID.Load()) == id {
					st.deviceID.Store(0)
					log.Printf("USB: iPad dicabut")
				}
			}
		})
		if err != nil && !hintShown {
			hintShown = true
			log.Printf("USB: tidak bisa hubungi Apple Mobile Device Service di %s (%v). "+
				"Install/buka app Apple Devices (atau iTunes) di PC biar layanan USB Apple jalan. "+
				"Mode Wi-Fi tetap bisa dipakai.", usbmuxAddr, err)
		}
		st.deviceID.Store(0)
		time.Sleep(3 * time.Second)
	}
}

func (s *server) runUSBSession(deviceID int) error {
	penConn, err := connectDevicePort(deviceID, usbPenPort)
	if err != nil {
		return err
	}
	streamConn, err := connectDevicePort(deviceID, usbStreamPort)
	if err != nil {
		penConn.Close()
		return err
	}
	defer penConn.Close()
	defer streamConn.Close()
	for _, c := range []net.Conn{penConn, streamConn} {
		if tc, ok := c.(*net.TCPConn); ok {
			_ = tc.SetNoDelay(true)
		}
	}

	sw, sh := s.cap.ScreenSize()
	welcome := []byte{'W'}
	welcome = binary.LittleEndian.AppendUint16(welcome, uint16(sw))
	welcome = binary.LittleEndian.AppendUint16(welcome, uint16(sh))
	if err := writeFrame16(penConn, welcome); err != nil {
		return fmt.Errorf("kirim welcome USB gagal: %w", err)
	}
	log.Printf("USB: terhubung ke app TabPen di iPad (layar PC %dx%d)", sw, sh)
	defer log.Printf("USB: sesi putus")

	var mode atomic.Int32 // 0 Intuos, 1 Cintiq
	done := make(chan struct{})
	defer close(done)
	go s.usbStreamWriter(streamConn, &mode, done)

	// Profil per aplikasi: kirim nama exe aktif ke iPad tiap berubah.
	var writeMu sync.Mutex
	go func() {
		last := ""
		for {
			select {
			case <-done:
				return
			case <-time.After(time.Second):
			}
			app := foregroundApp()
			if app != "" && app != last {
				last = app
				writeMu.Lock()
				_ = writeFrame16(penConn, append([]byte{'A'}, app...))
				writeMu.Unlock()
				log.Printf("USB: aplikasi aktif %s", app)
			}
		}
	}()

	for {
		payload, err := readFrame16(penConn)
		if err != nil {
			return fmt.Errorf("koneksi pencil USB putus: %w", err)
		}
		if len(payload) < 1 {
			continue
		}
		switch payload[0] {
		case 'P':
			if len(payload) < 2 {
				continue
			}
			count := int(payload[1])
			off := 2
			for i := 0; i < count && off+10 <= len(payload); i++ {
				s.injectEvent(parseSampleBytes(payload[off:off+10]), sw, sh)
				off += 10
			}
		case 'I':
			if len(payload) >= 9 {
				writeMu.Lock()
				_ = writeFrame16(penConn, append([]byte{'O'}, payload[1:9]...))
				writeMu.Unlock()
			}
		case 'K': // shortcut: mods u8 + vk u16 + action u8
			if len(payload) >= 5 {
				mods := int(payload[1])
				vk := int(binary.LittleEndian.Uint16(payload[2:4]))
				action := int(payload[4])
				if err := s.pen.Key(mods, vk, action); err != nil {
					log.Printf("USB shortcut key gagal: %v", err)
				}
			}
		case 'W': // wheel: mods u8 + dx i16 + dy i16
			if len(payload) >= 6 {
				mods := int(payload[1])
				dx := int(int16(binary.LittleEndian.Uint16(payload[2:4])))
				dy := int(int16(binary.LittleEndian.Uint16(payload[4:6])))
				if err := s.pen.Wheel(mods, dx, dy); err != nil {
					log.Printf("USB wheel gagal: %v", err)
				}
			}
		case 'S': // pengaturan stream: width u16 + quality u8 + fps u8
			if len(payload) >= 5 {
				w := int32(binary.LittleEndian.Uint16(payload[1:3]))
				q := int32(payload[3])
				fps := int32(payload[4])
				if w >= 640 && w <= 2560 {
					s.streamW.Store(w)
				}
				if q >= 30 && q <= 95 {
					s.streamQ.Store(q)
				}
				if fps >= 10 && fps <= 60 {
					s.streamFPS.Store(fps)
				}
				log.Printf("USB: pengaturan stream %dpx q%d %dfps", s.streamW.Load(), s.streamQ.Load(), s.streamFPS.Load())
			}
		case 'M':
			if len(payload) >= 2 {
				mode.Store(int32(payload[1]))
				log.Printf("USB: mode stream %s", map[int32]string{0: "Intuos (stream mati)", 1: "Cintiq (stream jalan)"}[mode.Load()])
			}
		}
	}
}

// usbStreamWriter mengirim frame JPEG layar selama mode Cintiq aktif.
// Resolusi/kualitas/fps diatur dari app iPad; kalau capture+encode lebih lambat,
// frame berikutnya langsung menyusul tanpa antrean (latency dijaga rendah).
func (s *server) usbStreamWriter(conn net.Conn, mode *atomic.Int32, done chan struct{}) {
	for {
		select {
		case <-done:
			return
		default:
		}
		if mode.Load() != 1 {
			time.Sleep(100 * time.Millisecond)
			continue
		}
		start := time.Now()
		frame, err := s.captureJPEG(int(s.streamW.Load()), int(s.streamQ.Load()))
		if err != nil {
			log.Printf("USB stream: capture gagal: %v", err)
			time.Sleep(500 * time.Millisecond)
			continue
		}
		hdr := make([]byte, 4)
		binary.LittleEndian.PutUint32(hdr, uint32(len(frame)))
		if _, err := conn.Write(hdr); err != nil {
			return
		}
		if _, err := conn.Write(frame); err != nil {
			return
		}
		if wait := time.Second/time.Duration(s.streamFPS.Load()) - time.Since(start); wait > 0 {
			time.Sleep(wait)
		}
	}
}

func writeFrame16(conn net.Conn, payload []byte) error {
	hdr := make([]byte, 2)
	binary.LittleEndian.PutUint16(hdr, uint16(len(payload)))
	if _, err := conn.Write(hdr); err != nil {
		return err
	}
	_, err := conn.Write(payload)
	return err
}

func readFrame16(conn net.Conn) ([]byte, error) {
	hdr := make([]byte, 2)
	if _, err := io.ReadFull(conn, hdr); err != nil {
		return nil, err
	}
	n := int(binary.LittleEndian.Uint16(hdr))
	if n > 8192 {
		return nil, fmt.Errorf("frame USB terlalu besar: %d", n)
	}
	payload := make([]byte, n)
	if _, err := io.ReadFull(conn, payload); err != nil {
		return nil, err
	}
	return payload, nil
}
