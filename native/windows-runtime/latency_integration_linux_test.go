package main

import (
	"bufio"
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"encoding/pem"
	"math/big"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

// Optional real-core test: RAAH_TEST_CORE must point at pinned sing-box 1.14.4.
// All HTTPS traffic terminates in a local authenticated HTTP proxy fixture.
func TestPinnedCoreCandidateRealHTTPSAndNoFallback(t *testing.T) {
	core := os.Getenv("RAAH_TEST_CORE")
	if core == "" {
		t.Skip("set RAAH_TEST_CORE for the pinned-core integration test")
	}
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	template := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "www.gstatic.com"}, DNSNames: []string{"www.gstatic.com"}, NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour), KeyUsage: x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	tlsCert := tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}
	proxy, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer proxy.Close()
	var requests atomic.Int32
	go func() {
		for {
			conn, err := proxy.Accept()
			if err != nil {
				return
			}
			go func() {
				defer conn.Close()
				conn.SetDeadline(time.Now().Add(5 * time.Second))
				req, err := http.ReadRequest(bufio.NewReader(conn))
				if err != nil || req.Method != "CONNECT" || req.Host != "www.gstatic.com:443" || req.Header.Get("Proxy-Authorization") == "" {
					return
				}
				conn.Write([]byte("HTTP/1.1 200 Connection Established\r\n\r\n"))
				secured := tls.Server(conn, &tls.Config{Certificates: []tls.Certificate{tlsCert}})
				defer secured.Close()
				req, err = http.ReadRequest(bufio.NewReader(secured))
				if err != nil || req.URL.Path != "/generate_204" {
					return
				}
				requests.Add(1)
				time.Sleep(10 * time.Millisecond)
				secured.Write([]byte("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n"))
			}()
		}
	}()
	control, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := control.Addr().(*net.TCPAddr).Port
	address := control.Addr().String()
	control.Close()
	config := candidateLatencyConfig(map[string]any{
		"route":       map[string]any{"final": "fixture"},
		"certificate": map[string]any{"store": "none", "certificate": []string{string(certPEM)}},
		"outbounds":   []any{map[string]any{"type": "http", "tag": "fixture", "server": "127.0.0.1", "server_port": proxy.Addr().(*net.TCPAddr).Port, "username": "fixture", "password": "private-fixture-secret"}},
	})
	config["experimental"] = map[string]any{"clash_api": map[string]any{"external_controller": address, "secret": "local-test-secret"}}
	data, err := json.Marshal(config)
	if err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(t.TempDir(), "config.json")
	if err := os.WriteFile(file, data, 0600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	trust := filepath.Join(filepath.Dir(file), "fixture-trust.pem")
	if err := os.WriteFile(trust, certPEM, 0600); err != nil {
		t.Fatal(err)
	}
	cmd := exec.CommandContext(ctx, core, "run", "-c", file)
	cmd.Env = append(os.Environ(), "SSL_CERT_FILE="+trust)
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { cancel(); _ = cmd.Wait() }()
	ready := false
	for i := 0; i < 50; i++ {
		conn, err := net.DialTimeout("tcp", address, 50*time.Millisecond)
		if err == nil {
			conn.Close()
			ready = true
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if !ready {
		t.Fatal("pinned core did not start")
	}
	session := &latencySession{ctx: ctx, port: port, secret: "local-test-secret", target: "fixture"}
	got := session.probe(ctx)
	if got.State != "ok" || got.Milliseconds == nil || requests.Load() != 1 {
		t.Fatalf("real HTTPS probe: %+v, proxy requests %d", got, requests.Load())
	}
	proxy.Close()
	got = session.probe(ctx)
	if got.State != "failed" || got.Milliseconds != nil || requests.Load() != 1 {
		t.Fatalf("must fail without proxy, never direct fallback: %+v", got)
	}
}
