package main

import (
	"net"
	"testing"
	"time"
)

func TestParsePlistAttached(t *testing.T) {
	data := []byte(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>MessageType</key>
	<string>Attached</string>
	<key>DeviceID</key>
	<integer>7</integer>
	<key>Properties</key>
	<dict>
		<key>ConnectionType</key>
		<string>USB</string>
		<key>SerialNumber</key>
		<string>00008110-001A2B3C</string>
		<key>ProductID</key>
		<integer>4779</integer>
	</dict>
</dict>
</plist>`)
	msg, err := parsePlistDict(data)
	if err != nil {
		t.Fatal(err)
	}
	if msg["MessageType"] != "Attached" || msg["DeviceID"] != "7" ||
		msg["Properties.ConnectionType"] != "USB" ||
		msg["Properties.SerialNumber"] != "00008110-001A2B3C" {
		t.Fatalf("parse plist salah: %v", msg)
	}
}

func TestParsePlistResult(t *testing.T) {
	data := []byte(`<plist version="1.0"><dict>
<key>MessageType</key><string>Result</string>
<key>Number</key><integer>0</integer>
</dict></plist>`)
	msg, err := parsePlistDict(data)
	if err != nil {
		t.Fatal(err)
	}
	if msg["MessageType"] != "Result" || msg["Number"] != "0" {
		t.Fatalf("parse result salah: %v", msg)
	}
}

func TestFrame16Roundtrip(t *testing.T) {
	a, b := net.Pipe()
	defer a.Close()
	defer b.Close()
	payload := []byte{'P', 2, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10}
	go func() { _ = writeFrame16(a, payload) }()
	_ = b.SetReadDeadline(time.Now().Add(2 * time.Second))
	got, err := readFrame16(b)
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != string(payload) {
		t.Fatalf("frame berubah: %v != %v", got, payload)
	}
}
