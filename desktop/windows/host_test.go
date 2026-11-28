package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"testing/fstest"
	"time"
)

type fakeBackend struct {
	mu      sync.Mutex
	calls   []string
	release chan struct{}
}

func (f *fakeBackend) Call(ctx context.Context, method string, args json.RawMessage) (json.RawMessage, *rpcError) {
	f.mu.Lock()
	f.calls = append(f.calls, method)
	f.mu.Unlock()
	if method == "connect" && f.release != nil {
		select {
		case <-f.release:
		case <-ctx.Done():
			return nil, &rpcError{"TIMEOUT", "timeout"}
		}
	}
	return json.RawMessage(`{"state":"disconnected"}`), nil
}
func (f *fakeBackend) Close() error { return nil }

func testHost(t *testing.T, backend nativeBackend) *desktopHost {
	t.Helper()
	h, err := newDesktopHost(backend, fstest.MapFS{"index.html": {Data: []byte(`<html><head><base href="/"></head><body></body></html>`)}, "canvaskit/test.wasm": {Data: []byte("wasm")}}, "127.0.0.1:41011", nil)
	if err != nil {
		t.Fatal(err)
	}
	return h
}

func bridgeRequest(h *desktopHost, body string) *http.Request {
	r := httptest.NewRequest(http.MethodPost, h.origin+h.prefix+"api", strings.NewReader(body))
	r.Header.Set("Origin", h.origin)
	r.Header.Set("Authorization", "Bearer "+h.token)
	r.Header.Set("Content-Type", "application/json")
	r.Header.Set("Sec-Fetch-Site", "same-origin")
	return r
}

func TestBridgeRejectsForeignOriginsAndTokens(t *testing.T) {
	for _, change := range []func(*http.Request){
		func(r *http.Request) { r.Host = "attacker.invalid" },
		func(r *http.Request) { r.Header.Set("Origin", "https://attacker.invalid") },
		func(r *http.Request) { r.Header.Del("Origin") },
		func(r *http.Request) { r.Header.Set("Authorization", "Bearer invalid") },
		func(r *http.Request) { r.Header.Set("Sec-Fetch-Site", "cross-site") },
	} {
		backend := &fakeBackend{}
		h := testHost(t, backend)
		r := bridgeRequest(h, `{"method":"disconnect","args":{}}`)
		change(r)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != http.StatusForbidden && w.Code != http.StatusNotFound {
			t.Fatalf("request accepted: %d", w.Code)
		}
		if len(backend.calls) != 0 {
			t.Fatal("unauthorized request reached runtime")
		}
	}
}

func TestBridgeAllowsOnlyBoundedValidMethods(t *testing.T) {
	backend := &fakeBackend{}
	h := testHost(t, backend)
	for _, body := range []string{`{"method":"executeShell","args":{}}`, `{"method":"status","args":[],"extra":1}`, `{"method":"status","args":{}} {}`, `{"method":"secureWrite","args":{"key":"raah.vault.v2","value":"` + strings.Repeat("x", maxBridgeBody) + `"}}`} {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, bridgeRequest(h, body))
		if len(backend.calls) != 0 {
			t.Fatal("invalid request reached runtime")
		}
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, bridgeRequest(h, `{"method":"status","args":{}}`))
	var reply envelope
	if json.Unmarshal(w.Body.Bytes(), &reply) != nil || reply.Error != nil || w.Code != 200 {
		t.Fatalf("status failed: %s", w.Body.String())
	}
	if len(backend.calls) != 1 || backend.calls[0] != "status" {
		t.Fatal("status did not reach runtime")
	}
}

func TestQRImagePickerDoesNotAcceptAPageSuppliedPath(t *testing.T) {
	h := testHost(t, &fakeBackend{})
	for _, test := range []struct {
		args string
		code string
	}{
		{args: `{}`, code: "UNAVAILABLE"},
		{args: `{"path":"C:\\secret.png"}`, code: "INVALID_INPUT"},
	} {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, bridgeRequest(h, `{"method":"pickQrImage","args":`+test.args+`}`))
		var reply envelope
		if err := json.Unmarshal(w.Body.Bytes(), &reply); err != nil || reply.Error == nil || reply.Error.Code != test.code {
			t.Fatalf("expected %s, got %s", test.code, w.Body.String())
		}
	}
}

func TestQRImagePickerReturnsOnlyTheSelectedFile(t *testing.T) {
	h := testHost(t, &fakeBackend{})
	name := filepath.Join(t.TempDir(), "chosen image.png")
	image := []byte("sample image")
	if err := os.WriteFile(name, image, 0600); err != nil {
		t.Fatal(err)
	}
	calls := 0
	h.pickQR = func() (*string, error) {
		calls++
		return &name, nil
	}
	request := func() *http.Request {
		return bridgeRequest(h, `{"method":"pickQrImage"}`)
	}
	unauthorized := request()
	unauthorized.Header.Del("Authorization")
	h.ServeHTTP(httptest.NewRecorder(), unauthorized)
	if calls != 0 {
		t.Fatal("unauthorized request opened the picker")
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, request())
	var response struct {
		Result []byte
		Error  *rpcError
	}
	if err := json.Unmarshal(w.Body.Bytes(), &response); err != nil ||
		response.Error != nil || string(response.Result) != string(image) || calls != 1 {
		t.Fatalf("selected image was not returned: %s", w.Body.String())
	}
	if strings.Contains(w.Body.String(), "chosen image") {
		t.Fatal("selected file name escaped to the browser")
	}

	if err := os.Truncate(name, maxQRImageBytes+1); err != nil {
		t.Fatal(err)
	}
	w = httptest.NewRecorder()
	h.ServeHTTP(w, request())
	if err := json.Unmarshal(w.Body.Bytes(), &response); err != nil ||
		response.Error == nil || response.Error.Code != "IMAGE_TOO_LARGE" || response.Result != nil {
		t.Fatalf("oversized image was not rejected: %s", w.Body.String())
	}

	h.pickQR = func() (*string, error) { return nil, nil }
	w = httptest.NewRecorder()
	h.ServeHTTP(w, request())
	if strings.TrimSpace(w.Body.String()) != `{"result":null}` {
		t.Fatalf("cancel was not returned as a null result: %s", w.Body.String())
	}
}

func TestSecretIndexAndAssets(t *testing.T) {
	h := testHost(t, &fakeBackend{})
	for _, path := range []string{"/", "/index.html", h.prefix + "../index.html"} {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", h.origin+path, nil))
		if w.Code != 404 {
			t.Fatalf("unexpected static route %s: %d", path, w.Code)
		}
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, httptest.NewRequest("GET", h.URL(), nil))
	if !strings.Contains(w.Body.String(), "__RAAH_DESKTOP__=true") || !strings.Contains(w.Body.String(), h.token) || !strings.Contains(w.Body.String(), `<base href="`+h.prefix+`">`) {
		t.Fatal("native injection missing")
	}
	if w.Header().Get("Access-Control-Allow-Origin") != "" {
		t.Fatal("host enabled CORS")
	}
	w = httptest.NewRecorder()
	h.ServeHTTP(w, httptest.NewRequest("GET", h.URL()+"canvaskit/test.wasm", nil))
	if w.Code != 200 || w.Body.String() != "wasm" {
		t.Fatal("local asset not served")
	}
}

func TestDisconnectCanRunWhileConnectPending(t *testing.T) {
	backend := &fakeBackend{release: make(chan struct{})}
	h := testHost(t, backend)
	connectDone := make(chan struct{})
	go func() {
		defer close(connectDone)
		h.ServeHTTP(httptest.NewRecorder(), bridgeRequest(h, `{"method":"connect","args":{}}`))
	}()
	deadline := time.Now().Add(time.Second)
	for {
		backend.mu.Lock()
		n := len(backend.calls)
		backend.mu.Unlock()
		if n > 0 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("connect did not start")
		}
		time.Sleep(time.Millisecond)
	}
	disconnectDone := make(chan struct{})
	go func() {
		defer close(disconnectDone)
		h.ServeHTTP(httptest.NewRecorder(), bridgeRequest(h, `{"method":"disconnect","args":{}}`))
	}()
	select {
	case <-disconnectDone:
	case <-time.After(time.Second):
		t.Fatal("disconnect blocked behind connect")
	}
	close(backend.release)
	<-connectDone
}

func TestSubscriptionHTTPSCertificateAndLimits(t *testing.T) {
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/large":
			_, _ = io.WriteString(w, strings.Repeat("x", maxSubscription+1))
		case "/downgrade":
			http.Redirect(w, r, "http://example.invalid/", http.StatusFound)
		case "/redirect":
			http.Redirect(w, r, "/redirect", http.StatusFound)
		default:
			_, _ = io.WriteString(w, "vless://example")
		}
	}))
	defer server.Close()
	if _, err := fetchSubscription(context.Background(), subscriptionClient(), server.URL); err == nil {
		t.Fatal("untrusted TLS certificate accepted")
	}
	trusted := server.Client()
	trusted.Timeout = 20 * time.Second
	trusted.CheckRedirect = subscriptionClient().CheckRedirect
	if result, err := fetchSubscription(context.Background(), trusted, server.URL); err != nil || result.Body != "vless://example" {
		t.Fatal("trusted HTTPS response rejected")
	}
	for _, address := range []string{"http://example.invalid/", "https://user:password@example.invalid/", server.URL + "/large", server.URL + "/downgrade", server.URL + "/redirect"} {
		if _, err := fetchSubscription(context.Background(), trusted, address); err == nil {
			t.Fatalf("unsafe/oversized subscription accepted: %s", address)
		}
	}
}

func TestSubscriptionResponseIncludesFinalUsageHeader(t *testing.T) {
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/redirect" {
			w.Header().Set("Subscription-Userinfo", "upload=99; download=99; total=99")
			http.Redirect(w, r, "/final", http.StatusFound)
			return
		}
		w.Header().Set("Subscription-Userinfo", "upload=12; download=34; total=500; expire=1796000000")
		_, _ = io.WriteString(w, "vless://fixture")
	}))
	defer server.Close()
	client := server.Client()
	client.CheckRedirect = subscriptionClient().CheckRedirect
	result, err := fetchSubscription(context.Background(), client, server.URL+"/redirect")
	if err != nil {
		t.Fatal(err)
	}
	encoded, err := json.Marshal(result)
	if err != nil {
		t.Fatal(err)
	}
	want := `{"body":"vless://fixture","userInfo":"upload=12; download=34; total=500; expire=1796000000"}`
	if string(encoded) != want {
		t.Fatalf("subscription body and final response metadata lost: %s", encoded)
	}
}

func TestSubscriptionOptionalMetadataDoesNotHideProfiles(t *testing.T) {
	for _, test := range []struct {
		name    string
		headers []string
	}{
		{"missing", nil},
		{"duplicate", []string{"upload=1; download=2", "upload=3; download=4"}},
		{"oversized", []string{strings.Repeat("x", 4097)}},
	} {
		t.Run(test.name, func(t *testing.T) {
			server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				for _, value := range test.headers {
					w.Header().Add("Subscription-Userinfo", value)
				}
				_, _ = io.WriteString(w, "vless://fixture")
			}))
			defer server.Close()
			result, err := fetchSubscription(context.Background(), server.Client(), server.URL)
			if err != nil || result.Body != "vless://fixture" || result.UserInfo != "" {
				t.Fatalf("optional metadata must preserve body: %#v %v", result, err)
			}
		})
	}
}

func TestTimeZoneSettingsUsesFixedSystemPage(t *testing.T) {
	h := testHost(t, &fakeBackend{})
	calls := 0
	h.openTimeZoneSettings = func() error {
		calls++
		return nil
	}
	for _, args := range []string{`{}`, `{"page":"https://example.org"}`} {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, bridgeRequest(h, `{"method":"openTimeZoneSettings","args":`+args+`}`))
		var result envelope
		if err := json.Unmarshal(w.Body.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
		switch {
		case args == `{}` && result.Error != nil:
			t.Fatalf("expected settings to open: %+v", result.Error)
		case args != `{}` && (result.Error == nil || result.Error.Code != "INVALID_INPUT"):
			t.Fatal("the page may not supply a settings URL")
		}
	}
	if calls != 1 {
		t.Fatalf("expected a single settings launch, got %d", calls)
	}
}
