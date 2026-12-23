package main

// Klien usbmuxd minimal: ngobrol dengan Apple Mobile Device Service di
// Windows (127.0.0.1:27015) buat membuka tunnel TCP ke port yang didengar
// app TabPen di iPad, lewat kabel USB. Tanpa dependency eksternal.
//
// Protokol: header 16 byte little-endian
//   [total length][version=1][type=8 plist][tag]
// diikuti payload XML plist. Sesudah Connect sukses (Result Number=0),
// koneksi berubah jadi pipa byte mentah ke port di iPad.

import (
	"encoding/binary"
	"encoding/xml"
	"fmt"
	"io"
	"net"
	"strconv"
	"strings"
	"time"
)

const usbmuxAddr = "127.0.0.1:27015"

type usbmuxConn struct {
	conn net.Conn
	tag  uint32
}

func dialUsbmux() (*usbmuxConn, error) {
	c, err := net.DialTimeout("tcp", usbmuxAddr, 3*time.Second)
	if err != nil {
		return nil, err
	}
	return &usbmuxConn{conn: c}, nil
}

func (u *usbmuxConn) Close() { _ = u.conn.Close() }

// sendPlist mengirim satu pesan plist. dict adalah pasangan key/value
// berurutan; value boleh string atau int.
func (u *usbmuxConn) sendPlist(dict [][2]any) error {
	var b strings.Builder
	b.WriteString(`<?xml version="1.0" encoding="UTF-8"?>` + "\n")
	b.WriteString(`<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">` + "\n")
	b.WriteString("<plist version=\"1.0\">\n<dict>\n")
	for _, kv := range dict {
		key, _ := kv[0].(string)
		fmt.Fprintf(&b, "\t<key>%s</key>\n", key)
		switch v := kv[1].(type) {
		case string:
			fmt.Fprintf(&b, "\t<string>%s</string>\n", xmlEscape(v))
		case int:
			fmt.Fprintf(&b, "\t<integer>%d</integer>\n", v)
		}
	}
	b.WriteString("</dict>\n</plist>\n")
	payload := []byte(b.String())

	u.tag++
	hdr := make([]byte, 16)
	binary.LittleEndian.PutUint32(hdr[0:4], uint32(16+len(payload)))
	binary.LittleEndian.PutUint32(hdr[4:8], 1)  // version: XML plist
	binary.LittleEndian.PutUint32(hdr[8:12], 8) // type: plist
	binary.LittleEndian.PutUint32(hdr[12:16], u.tag)
	if _, err := u.conn.Write(hdr); err != nil {
		return err
	}
	_, err := u.conn.Write(payload)
	return err
}

// readPlist membaca satu pesan dan mengembalikan dict datar hasil parse.
// Nilai nested (mis. Properties) diratakan dengan prefix "Properties.".
func (u *usbmuxConn) readPlist() (map[string]string, error) {
	hdr := make([]byte, 16)
	if _, err := io.ReadFull(u.conn, hdr); err != nil {
		return nil, err
	}
	total := binary.LittleEndian.Uint32(hdr[0:4])
	if total < 16 || total > 1<<20 {
		return nil, fmt.Errorf("panjang pesan usbmux tidak wajar: %d", total)
	}
	payload := make([]byte, total-16)
	if _, err := io.ReadFull(u.conn, payload); err != nil {
		return nil, err
	}
	return parsePlistDict(payload)
}

func xmlEscape(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;")
	return r.Replace(s)
}

// parsePlistDict mem-parse XML plist dict sederhana (string/integer/dict
// bersarang satu-dua level) jadi map datar.
func parsePlistDict(data []byte) (map[string]string, error) {
	dec := xml.NewDecoder(strings.NewReader(string(data)))
	out := map[string]string{}
	var keyStack []string
	var curKey string
	var inKey bool
	var text strings.Builder

	flush := func(elem string) {
		val := strings.TrimSpace(text.String())
		text.Reset()
		if elem == "key" {
			curKey = val
			return
		}
		if curKey == "" {
			return
		}
		full := curKey
		if len(keyStack) > 0 {
			full = strings.Join(keyStack, ".") + "." + curKey
		}
		out[full] = val
		curKey = ""
	}

	for {
		tok, err := dec.Token()
		if err == io.EOF {
			break
		}
		if err != nil {
			return nil, err
		}
		switch t := tok.(type) {
		case xml.StartElement:
			text.Reset()
			if t.Name.Local == "key" {
				inKey = true
			}
			if t.Name.Local == "dict" && curKey != "" {
				keyStack = append(keyStack, curKey)
				curKey = ""
			}
		case xml.EndElement:
			switch t.Name.Local {
			case "key":
				flush("key")
				inKey = false
			case "string", "integer", "real", "true", "false":
				if t.Name.Local == "true" || t.Name.Local == "false" {
					text.WriteString(t.Name.Local)
				}
				flush(t.Name.Local)
			case "dict":
				if len(keyStack) > 0 {
					keyStack = keyStack[:len(keyStack)-1]
				}
			}
		case xml.CharData:
			if inKey || curKey != "" {
				text.Write([]byte(t))
			}
		}
	}
	return out, nil
}

// listenDevices membuka koneksi Listen dan memanggil onEvent untuk tiap
// event Attached/Detached sampai koneksi putus.
func listenDevices(onEvent func(msg map[string]string)) error {
	u, err := dialUsbmux()
	if err != nil {
		return err
	}
	defer u.Close()
	err = u.sendPlist([][2]any{
		{"MessageType", "Listen"},
		{"ClientVersionString", "TabPen"},
		{"ProgName", "TabPen"},
		{"kLibUSBMuxVersion", 3},
	})
	if err != nil {
		return err
	}
	for {
		msg, err := u.readPlist()
		if err != nil {
			return err
		}
		onEvent(msg)
	}
}

// connectDevicePort membuka tunnel ke port TCP di iPad. Sesudah sukses,
// net.Conn yang dikembalikan adalah pipa mentah ke app di iPad.
func connectDevicePort(deviceID int, port int) (net.Conn, error) {
	u, err := dialUsbmux()
	if err != nil {
		return nil, err
	}
	// PortNumber wajib network byte order (byte-swapped).
	swapped := ((port & 0xFF) << 8) | ((port >> 8) & 0xFF)

	err = u.sendPlist([][2]any{
		{"MessageType", "Connect"},
		{"DeviceID", deviceID},
		{"PortNumber", swapped},
	})
	if err != nil {
		u.Close()
		return nil, err
	}
	_ = u.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	msg, err := u.readPlist()
	if err != nil {
		u.Close()
		return nil, err
	}
	_ = u.conn.SetReadDeadline(time.Time{})
	if msg["MessageType"] != "Result" {
		u.Close()
		return nil, fmt.Errorf("balasan usbmux tidak dikenal: %v", msg)
	}
	num, _ := strconv.Atoi(msg["Number"])
	if num != 0 {
		u.Close()
		return nil, fmt.Errorf("usbmux Connect ditolak (Number=%d), app TabPen di iPad mungkin belum kebuka", num)
	}
	return u.conn, nil
}
