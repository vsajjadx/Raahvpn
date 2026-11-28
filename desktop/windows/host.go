package main

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"mime"
	"net"
	"net/http"
	"net/url"
	"os"
	"path"
	"strings"
	"time"
)

// An 8 MiB vault can double when encoded as a JSON string. Keep a small,
// bounded allowance for the method/key envelope rather than rejecting a vault
// precisely at its supported size.
const maxBridgeBody = (16 << 20) + (64 << 10)
const maxSubscription = 2 << 20
const maxQRImageBytes = 16 << 20

type rpcError struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

func (e *rpcError) Error() string { return e.Message }

type envelope struct {
	Result any       `json:"result"`
	Error  *rpcError `json:"error,omitempty"`
}

type hostRequest struct {
	Method string          `json:"method"`
	Args   json.RawMessage `json:"args"`
}

type nativeBackend interface {
	Call(context.Context, string, json.RawMessage) (json.RawMessage, *rpcError)
	Close() error
}

type desktopHost struct {
	backend              nativeBackend
	assets               fs.FS
	host                 string
	origin               string
	prefix               string
	token                string
	index                []byte
	pick                 func() (*string, error)
	pickQR               func() (*string, error)
	pickImportFile       func(bool) (*string, error)
	pickShareDestination func(string) (*string, error)
	openTimeZoneSettings func() error
	openIpMapAttribution func() error
	windowControl        func(string) bool
	client               *http.Client
}

var nativeMethods = map[string]bool{
	"capabilities": true, "status": true, "connect": true, "replaceActive": true, "disconnect": true,
	"listApps": true, "secureRead": true, "secureWrite": true,
	"protectionStatus": true, "setProtection": true, "probeLatency": true,
	"nativeCapabilities": true, "connectNative": true,
}

func secret() (string, error) {
	var value [32]byte
	if _, err := rand.Read(value[:]); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(value[:]), nil
}

func newDesktopHost(backend nativeBackend, assets fs.FS, address string, picker func() (*string, error)) (*desktopHost, error) {
	token, err := secret()
	if err != nil {
		return nil, err
	}
	segment, err := secret()
	if err != nil {
		return nil, err
	}
	index, err := fs.ReadFile(assets, "index.html")
	if err != nil {
		return nil, err
	}
	h := &desktopHost{
		backend: backend, assets: assets, host: address,
		origin: "http://" + address, prefix: "/s/" + segment + "/",
		token: token, pick: picker, client: subscriptionClient(),
	}
	// Inject the capability only into this locally served document, never via
	// WebView2 Init/Bind, which would expose it after external navigation.
	api, _ := json.Marshal(h.prefix + "api")
	auth, _ := json.Marshal("Bearer " + token)
	script := `<script>globalThis.__RAAH_DESKTOP__=true;globalThis.raahHostCall=async function(requestJsonString){const response=await fetch(` + string(api) + `,{method:'POST',headers:{'Content-Type':'application/json','Authorization':` + string(auth) + `},body:requestJsonString,credentials:'omit',cache:'no-store'});return await response.text();};</script>`
	text := strings.Replace(string(index), `<base href="/">`, `<base href="`+h.prefix+`">`, 1)
	if !strings.Contains(text, "<head>") {
		return nil, errors.New("web index is invalid")
	}
	h.index = []byte(strings.Replace(text, "<head>", "<head>"+script, 1))
	return h, nil
}

func (h *desktopHost) URL() string { return h.origin + h.prefix }

func (h *desktopHost) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("Cross-Origin-Resource-Policy", "same-origin")
	w.Header().Set("Content-Security-Policy", "default-src 'self'; script-src 'self' 'unsafe-inline' 'unsafe-eval' 'wasm-unsafe-eval' blob:; connect-src 'self'; img-src 'self' data: blob:; style-src 'self' 'unsafe-inline'; font-src 'self' data:; worker-src 'self' blob:; frame-src 'none'; frame-ancestors 'none'; object-src 'none'; base-uri 'self'; form-action 'none'")
	if r.Host != h.host || !strings.HasPrefix(r.URL.Path, h.prefix) {
		http.NotFound(w, r)
		return
	}
	if r.URL.Path == h.prefix+"api" {
		h.api(w, r)
		return
	}
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	// Serving only the unpredictable path also keeps another local page from
	// discovering the injected token merely by enumerating listening ports.
	name := strings.TrimPrefix(r.URL.Path, h.prefix)
	if name == "" || name == "index.html" {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		if r.Method != http.MethodHead {
			_, _ = w.Write(h.index)
		}
		return
	}
	if strings.Contains(name, "\\") || !fs.ValidPath(name) || path.Clean(name) != name {
		http.NotFound(w, r)
		return
	}
	// FileServer supplies the correct MIME types for CanvasKit WASM and fonts.
	http.StripPrefix(h.prefix, http.FileServerFS(h.assets)).ServeHTTP(w, r)
}

func (h *desktopHost) api(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	if r.Method != http.MethodPost {
		writeEnvelope(w, http.StatusMethodNotAllowed, nil, "METHOD_NOT_ALLOWED", "This request is not allowed.")
		return
	}
	if r.Header.Get("Origin") != h.origin ||
		subtle.ConstantTimeCompare([]byte(r.Header.Get("Authorization")), []byte("Bearer "+h.token)) != 1 ||
		(r.Header.Get("Sec-Fetch-Site") != "" && r.Header.Get("Sec-Fetch-Site") != "same-origin") {
		writeEnvelope(w, http.StatusForbidden, nil, "FORBIDDEN", "This request is not allowed.")
		return
	}
	mediaType, _, mediaError := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if mediaError != nil || mediaType != "application/json" {
		writeEnvelope(w, http.StatusUnsupportedMediaType, nil, "INVALID_INPUT", "A JSON request is required.")
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxBridgeBody)
	defer r.Body.Close()
	decoder := json.NewDecoder(r.Body)
	decoder.DisallowUnknownFields()
	var request hostRequest
	if err := decoder.Decode(&request); err != nil {
		writeEnvelope(w, http.StatusBadRequest, nil, "INVALID_INPUT", "The request is invalid or too large.")
		return
	}
	var extra any
	if decoder.Decode(&extra) != io.EOF {
		writeEnvelope(w, http.StatusBadRequest, nil, "INVALID_INPUT", "The request is invalid.")
		return
	}
	if len(request.Args) == 0 || string(request.Args) == "null" {
		request.Args = json.RawMessage(`{}`)
	}
	if request.Args[0] != '{' {
		writeEnvelope(w, http.StatusBadRequest, nil, "INVALID_INPUT", "The request arguments are invalid.")
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 90*time.Second)
	defer cancel()
	if request.Method == "pickExecutable" {
		if h.pick == nil {
			writeEnvelope(w, http.StatusOK, nil, "UNAVAILABLE", "The file picker is unavailable.")
			return
		}
		value, err := h.pick()
		if err != nil {
			writeEnvelope(w, http.StatusOK, nil, "PICK_FAILED", "An executable file could not be selected.")
			return
		}
		writeEnvelope(w, http.StatusOK, value, "", "")
		return
	}
	if request.Method == "pickQrImage" {
		var args map[string]json.RawMessage
		if json.Unmarshal(request.Args, &args) != nil || len(args) != 0 {
			writeEnvelope(w, http.StatusOK, nil, "INVALID_INPUT", "Choose an image in the file picker.")
			return
		}
		if h.pickQR == nil {
			writeEnvelope(w, http.StatusOK, nil, "UNAVAILABLE", "The QR image picker is unavailable.")
			return
		}
		selected, err := h.pickQR()
		if err != nil {
			writeEnvelope(w, http.StatusOK, nil, "PICK_FAILED", "Could not open the QR image picker.")
			return
		}
		if selected == nil {
			writeEnvelope(w, http.StatusOK, nil, "", "")
			return
		}
		image, readError := readQRImage(*selected)
		if readError != nil {
			writeEnvelope(w, http.StatusOK, nil, readError.Code, readError.Message)
			return
		}
		writeEnvelope(w, http.StatusOK, image, "", "")
		return
	}
	if request.Method == "pickProfileFile" {
		h.pickProfileFile(w, request.Args)
		return
	}
	if request.Method == "saveProfileBackup" {
		h.saveProfileBackup(ctx, w, request.Args)
		return
	}
	if request.Method == "saveSharedEntry" {
		h.saveSharedEntry(ctx, w, request.Args)
		return
	}
	if request.Method == "windowAction" {
		var args map[string]string
		if json.Unmarshal(request.Args, &args) != nil || len(args) != 1 {
			writeEnvelope(w, http.StatusOK, nil, "INVALID_INPUT", "Invalid window command.")
			return
		}
		action := args["action"]
		if action != "move" && action != "minimize" && action != "close" {
			writeEnvelope(w, http.StatusOK, nil, "INVALID_INPUT", "Invalid window command.")
			return
		}
		if h.windowControl == nil || !h.windowControl(action) {
			writeEnvelope(w, http.StatusOK, nil, "UNAVAILABLE", "Window controls are unavailable.")
			return
		}
		writeEnvelope(w, http.StatusOK, true, "", "")
		return
	}
	if request.Method == "openIpMapAttribution" {
		var args map[string]json.RawMessage
		if json.Unmarshal(request.Args, &args) != nil || len(args) != 0 {
			writeEnvelope(w, http.StatusOK, nil, "INVALID_INPUT", "Unexpected map attribution arguments.")
			return
		}
		if h.openIpMapAttribution == nil || h.openIpMapAttribution() != nil {
			writeEnvelope(w, http.StatusOK, nil, "UNAVAILABLE", "Could not open the IP data provider website.")
			return
		}
		writeEnvelope(w, http.StatusOK, nil, "", "")
		return
	}
	if request.Method == "openTimeZoneSettings" {
		var args map[string]json.RawMessage
		if json.Unmarshal(request.Args, &args) != nil || len(args) != 0 {
			writeEnvelope(w, http.StatusOK, nil, "INVALID_INPUT", "Unexpected date and time settings arguments.")
			return
		}
		if h.openTimeZoneSettings == nil || h.openTimeZoneSettings() != nil {
			writeEnvelope(w, http.StatusOK, nil, "SETTINGS_UNAVAILABLE", "Could not open Windows date and time settings.")
			return
		}
		writeEnvelope(w, http.StatusOK, nil, "", "")
		return
	}
	if request.Method == "fetchSubscription" {
		var args struct {
			URL string `json:"url"`
		}
		if json.Unmarshal(request.Args, &args) != nil {
			writeEnvelope(w, http.StatusOK, nil, "INVALID_INPUT", "The subscription URL is invalid.")
			return
		}
		value, err := fetchSubscription(ctx, h.client, args.URL)
		if err != nil {
			writeEnvelope(w, http.StatusOK, nil, "FETCH_FAILED", "The subscription could not be downloaded. Check its HTTPS address, certificate and your connection.")
			return
		}
		writeEnvelope(w, http.StatusOK, value, "", "")
		return
	}
	if !nativeMethods[request.Method] || h.backend == nil {
		writeEnvelope(w, http.StatusOK, nil, "UNKNOWN_METHOD", "This operation is unavailable.")
		return
	}
	result, err := h.backend.Call(ctx, request.Method, request.Args)
	if err != nil {
		writeEnvelope(w, http.StatusOK, nil, err.Code, err.Message)
		return
	}
	if len(result) == 0 {
		result = json.RawMessage(`null`)
	}
	writeEnvelope(w, http.StatusOK, result, "", "")
}

func readQRImage(name string) ([]byte, *rpcError) {
	readError := &rpcError{"READ_FAILED", "Could not read the selected QR image."}
	tooLarge := &rpcError{"IMAGE_TOO_LARGE", "Choose a QR image up to 16 MB."}
	file, err := os.Open(name)
	if err != nil {
		return nil, readError
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return nil, readError
	}
	if info.Size() > maxQRImageBytes {
		return nil, tooLarge
	}
	data, err := io.ReadAll(io.LimitReader(file, maxQRImageBytes+1))
	if err != nil || len(data) == 0 {
		return nil, readError
	}
	if len(data) > maxQRImageBytes {
		return nil, tooLarge
	}
	return data, nil
}

func writeEnvelope(w http.ResponseWriter, status int, result any, code, message string) {
	value := envelope{Result: result}
	if code != "" {
		value.Error = &rpcError{Code: code, Message: message}
	}
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(value)
}

func subscriptionURL(text string) (*url.URL, error) {
	if len(text) > 16384 {
		return nil, errors.New("URL too long")
	}
	u, err := url.Parse(text)
	if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || u.Fragment != "" {
		return nil, errors.New("invalid subscription URL")
	}
	return u, nil
}

func subscriptionClient() *http.Client {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.ResponseHeaderTimeout = 15 * time.Second
	return &http.Client{
		Transport: transport, Timeout: 20 * time.Second,
		CheckRedirect: func(request *http.Request, via []*http.Request) error {
			if len(via) > 3 {
				return errors.New("redirect limit")
			}
			_, err := subscriptionURL(request.URL.String())
			return err
		},
	}
}

type subscriptionResponse struct {
	Body     string `json:"body"`
	UserInfo string `json:"userInfo,omitempty"`
}

func fetchSubscription(ctx context.Context, client *http.Client, text string) (subscriptionResponse, error) {
	u, err := subscriptionURL(text)
	if err != nil {
		return subscriptionResponse{}, err
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		return subscriptionResponse{}, err
	}
	request.Header.Set("User-Agent", "Raah/0.2")
	request.Header.Set("Accept", "application/json, text/plain, */*;q=0.1")
	response, err := client.Do(request)
	if err != nil {
		return subscriptionResponse{}, errors.New("subscription request failed")
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return subscriptionResponse{}, errors.New("subscription response failed")
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, maxSubscription+1))
	if err != nil || len(data) > maxSubscription || len(data) == 0 {
		return subscriptionResponse{}, errors.New("subscription size invalid")
	}
	value := subscriptionResponse{Body: string(data)}
	if headers := response.Header.Values("Subscription-Userinfo"); len(headers) == 1 && len(headers[0]) <= 4096 {
		value.UserInfo = headers[0]
	}
	return value, nil
}

func loopbackListener() (net.Listener, error) { return net.Listen("tcp4", "127.0.0.1:0") }
