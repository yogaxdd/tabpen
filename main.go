package main

// TabPen — iPad jadi drawing tablet buat PC Windows.
// Mode Intuos: layar iPad kosong, gambar sambil lihat monitor PC.
// Mode Cintiq: layar PC tampil di iPad, gambar langsung di atasnya.
// Koneksi v0.1: Wi-Fi LAN yang sama, iPad cukup buka Safari.

import (
	"bytes"
	"crypto/rand"
	"crypto/subtle"
	_ "embed"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"image/jpeg"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const version = "0.4.1"

//go:embed client.html
var clientHTML string

type server struct {
	token string
	pin   string
	port  int

	sessMu   sync.Mutex
	sessions map[uint32]string // session id -> IP iPad (UDP native app)
	pen      PenBackend
	cap      Capturer
	start    time.Time

	wsClients     atomic.Int64
	streamClients atomic.Int64
	penEvents     atomic.Int64
	penDowns      atomic.Int64
	injectErrors  atomic.Int64
	lastPressure  atomic.Int64 // milli, 0..1000

	// Pengaturan stream Cintiq (diatur dari app iPad).
	streamW   atomic.Int32
	streamQ   atomic.Int32
	streamFPS atomic.Int32
}

type penMessage struct {
	T  string       `json:"t"`
	TS int64        `json:"ts"`
	Ev [][7]float64 `json:"ev"` // phase,x,y,p,tiltX,tiltY,btn
}

func main() {
	port := flag.Int("port", 8787, "port server")
	tokenFlag := flag.String("token", "", "token akses web (kosong = acak tiap jalan)")
	pinFlag := flag.String("pin", "", "PIN 4 digit buat app iPad (kosong = acak tiap jalan)")
	flag.Parse()

	setupLogging()

	token := *tokenFlag
	if token == "" {
		b := make([]byte, 4)
		if _, err := rand.Read(b); err != nil {
			log.Fatalf("gagal bikin token: %v", err)
		}
		token = hex.EncodeToString(b)
	}

	pin := *pinFlag
	if pin == "" {
		b := make([]byte, 2)
		if _, err := rand.Read(b); err != nil {
			log.Fatalf("gagal bikin PIN: %v", err)
		}
		pin = fmt.Sprintf("%04d", (int(b[0])<<8|int(b[1]))%10000)
	}

	pen, capturer, err := newPlatform()
	if err != nil {
		log.Fatalf("gagal inisialisasi pen/capture: %v", err)
	}
	defer pen.Close()
	defer capturer.Close()

	s := &server{token: token, pin: pin, port: *port, pen: pen, cap: capturer, start: time.Now(), sessions: map[uint32]string{}}
	s.streamW.Store(1600)
	s.streamQ.Store(70)
	s.streamFPS.Store(30)
	sw, sh := capturer.ScreenSize()

	mux := http.NewServeMux()
	mux.HandleFunc("/", s.handleRoot)
	mux.HandleFunc("/ws", s.handleWS)
	mux.HandleFunc("/stream", s.handleStream)
	mux.HandleFunc("/status", s.handleStatus)

	addr := fmt.Sprintf(":%d", *port)
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		log.Fatalf("port %d tidak bisa dipakai (%v). TabPen lain masih jalan? Tutup dulu, atau jalanin dengan -port lain.", *port, err)
	}

	fmt.Println("==============================================")
	fmt.Printf("  TabPen v%s — iPad jadi drawing tablet\n", version)
	fmt.Println("==============================================")
	fmt.Printf("Layar PC terdeteksi: %dx%d\n", sw, sh)
	fmt.Println()
	fmt.Println("1. Pastikan iPad dan PC di Wi-Fi yang sama.")
	fmt.Printf("2. Di app TabPen iPad: pilih PC ini, masukin PIN:  %s\n", pin)
	fmt.Println("   Atau tanpa app, buka alamat ini di Safari iPad:")
	for _, ip := range lanIPs() {
		fmt.Printf("     http://%s:%d/?k=%s\n", ip, *port, token)
	}
	fmt.Printf("     (di PC sendiri: http://localhost:%d/?k=%s)\n", *port, token)
	fmt.Println("3. Kalau Windows Firewall nanya, pilih Allow / Izinkan (Private).")
	fmt.Println()
	fmt.Println("USB (paling smooth): colok iPad pakai kabel data, buka app TabPen")
	fmt.Println("di iPad, pilih mode USB. PC nyambung sendiri lewat kabel.")
	fmt.Println()
	fmt.Println("Mode Intuos = gambar di iPad, lihat monitor PC.")
	fmt.Println("Mode Cintiq = layar PC tampil di iPad, gambar di atasnya.")
	fmt.Println("Tekan Ctrl+C buat berhenti. Log juga ditulis ke tabpen.log.")
	fmt.Println()

	go s.serveUDP()
	go s.discoveryLoop()
	go s.usbLoop()

	log.Printf("TabPen v%s jalan di port %d, layar %dx%d, PIN app %s", version, *port, sw, sh, pin)
	srv := &http.Server{Handler: mux}
	if err := srv.Serve(ln); err != nil {
		log.Fatalf("server berhenti: %v", err)
	}
}

func setupLogging() {
	log.SetFlags(log.LstdFlags)
	exe, err := os.Executable()
	if err != nil {
		return
	}
	f, err := os.OpenFile(filepath.Join(filepath.Dir(exe), "tabpen.log"),
		os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644)
	if err != nil {
		return
	}
	log.SetOutput(io.MultiWriter(os.Stderr, f))
}

func lanIPs() []string {
	var ips []string
	ifaces, err := net.Interfaces()
	if err != nil {
		return ips
	}
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, a := range addrs {
			var ip net.IP
			switch v := a.(type) {
			case *net.IPNet:
				ip = v.IP
			case *net.IPAddr:
				ip = v.IP
			}
			if ip4 := ip.To4(); ip4 != nil {
				ips = append(ips, ip4.String())
			}
		}
	}
	if len(ips) == 0 {
		ips = append(ips, "127.0.0.1")
	}
	return ips
}

func (s *server) authorized(r *http.Request) bool {
	k := r.URL.Query().Get("k")
	if k == "" {
		k = r.Header.Get("X-TabPen-Token")
	}
	return subtle.ConstantTimeCompare([]byte(k), []byte(s.token)) == 1
}

func (s *server) handleRoot(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/" {
		http.NotFound(w, r)
		return
	}
	if !s.authorized(r) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.WriteHeader(http.StatusUnauthorized)
		fmt.Fprint(w, `<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
<body style="font-family:system-ui;background:#111;color:#eee;padding:24px">
<h2>TabPen</h2><p>Alamatnya kurang token. Buka alamat lengkap yang tampil di jendela TabPen di PC
(bentuknya <code>http://192.168.x.x:8787/?k=xxxxxxxx</code>).</p></body>`)
		return
	}
	page := strings.ReplaceAll(clientHTML, "__TOKEN__", s.token)
	page = strings.ReplaceAll(page, "__VERSION__", version)
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	fmt.Fprint(w, page)
}

func (s *server) handleStatus(w http.ResponseWriter, r *http.Request) {
	if !s.authorized(r) {
		http.Error(w, "token salah", http.StatusUnauthorized)
		return
	}
	sw, sh := s.cap.ScreenSize()
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]any{
		"version":       version,
		"screenW":       sw,
		"screenH":       sh,
		"uptimeSec":     int(time.Since(s.start).Seconds()),
		"wsClients":     s.wsClients.Load(),
		"streamClients": s.streamClients.Load(),
		"penEvents":     s.penEvents.Load(),
		"penDowns":      s.penDowns.Load(),
		"injectErrors":  s.injectErrors.Load(),
		"lastPressure":  float64(s.lastPressure.Load()) / 1000,
	})
}

func (s *server) handleWS(w http.ResponseWriter, r *http.Request) {
	if !s.authorized(r) {
		http.Error(w, "token salah", http.StatusUnauthorized)
		return
	}
	conn, err := upgradeWS(w, r)
	if err != nil {
		log.Printf("websocket gagal: %v", err)
		return
	}
	s.wsClients.Add(1)
	remote := r.RemoteAddr
	log.Printf("iPad terhubung (pen) dari %s", remote)
	defer func() {
		s.wsClients.Add(-1)
		conn.close()
		log.Printf("iPad putus (pen) dari %s", remote)
	}()

	sw, sh := s.cap.ScreenSize()
	_ = conn.writeText(fmt.Sprintf(`{"t":"hello","version":%q,"screenW":%d,"screenH":%d}`, version, sw, sh))

	for {
		_, payload, err := conn.readMessage()
		if err != nil {
			return
		}
		var msg penMessage
		if err := json.Unmarshal(payload, &msg); err != nil {
			continue
		}
		switch msg.T {
		case "ping":
			_ = conn.writeText(fmt.Sprintf(`{"t":"pong","ts":%d}`, msg.TS))
		case "pen":
			for _, e := range msg.Ev {
				ev := PenEvent{
					Phase: int(e[0]),
					X:     clamp01(e[1]),
					Y:     clamp01(e[2]),
					P:     clamp01(e[3]),
					TX:    clampRange(e[4], -90, 90),
					TY:    clampRange(e[5], -90, 90),
					Btn:   int(e[6]),
				}
				s.injectEvent(ev, sw, sh)
			}
		}
	}
}

// handleStream sends the PC screen as MJPEG for Cintiq mode.
// Query: w=max width, q=jpeg quality, fps=frame cap.
func (s *server) handleStream(w http.ResponseWriter, r *http.Request) {
	if !s.authorized(r) {
		http.Error(w, "token salah", http.StatusUnauthorized)
		return
	}
	maxW := queryInt(r, "w", 1280, 320, 2560)
	quality := queryInt(r, "q", 65, 20, 95)
	fps := queryInt(r, "fps", 20, 1, 60)

	flusher, ok := w.(http.Flusher)
	if !ok {
		http.Error(w, "streaming tidak didukung", http.StatusInternalServerError)
		return
	}
	s.streamClients.Add(1)
	log.Printf("stream layar mulai untuk %s (w=%d q=%d fps=%d)", r.RemoteAddr, maxW, quality, fps)
	defer func() {
		s.streamClients.Add(-1)
		log.Printf("stream layar berhenti untuk %s", r.RemoteAddr)
	}()

	w.Header().Set("Content-Type", "multipart/x-mixed-replace; boundary=tabpenframe")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Accel-Buffering", "no")

	interval := time.Second / time.Duration(fps)
	for {
		start := time.Now()
		frame, err := s.captureJPEG(maxW, quality)
		if err != nil {
			log.Printf("capture layar gagal: %v", err)
			return
		}
		if _, err := fmt.Fprintf(w, "--tabpenframe\r\nContent-Type: image/jpeg\r\nContent-Length: %d\r\n\r\n", len(frame)); err != nil {
			return
		}
		if _, err := w.Write(frame); err != nil {
			return
		}
		if _, err := io.WriteString(w, "\r\n"); err != nil {
			return
		}
		flusher.Flush()
		if wait := interval - time.Since(start); wait > 0 {
			select {
			case <-time.After(wait):
			case <-r.Context().Done():
				return
			}
		}
	}
}

func queryInt(r *http.Request, name string, def, lo, hi int) int {
	v, err := strconv.Atoi(r.URL.Query().Get(name))
	if err != nil {
		return def
	}
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// captureJPEG menangkap layar jadi JPEG. Di Windows memakai encoder
// GDI+ native yang jauh lebih cepat dari encoder Go.
func (s *server) captureJPEG(maxW, quality int) ([]byte, error) {
	if jc, ok := s.cap.(interface {
		CaptureJPEG(maxW, quality int) ([]byte, error)
	}); ok {
		return jc.CaptureJPEG(maxW, quality)
	}
	img, err := s.cap.Capture(maxW)
	if err != nil {
		return nil, err
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: quality}); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}

// injectEvent dipakai bareng jalur WebSocket (Safari) dan UDP (app native).
func (s *server) injectEvent(ev PenEvent, sw, sh int) {
	s.penEvents.Add(1)
	if ev.Phase == 1 {
		s.penDowns.Add(1)
	}
	s.lastPressure.Store(int64(ev.P * 1000))
	if err := s.pen.Inject(ev, sw, sh); err != nil {
		n := s.injectErrors.Add(1)
		if n <= 5 || n%100 == 0 {
			log.Printf("inject pen gagal (#%d): %v", n, err)
		}
	}
}
