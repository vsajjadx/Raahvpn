//go:build windows

package main

import (
	"context"
	"encoding/json"
	"io/fs"
	"net/http"
	"os"
	"runtime"
	"testing"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"

	"github.com/jchv/go-webview2/webviewloader"
)

type startupFixtureBackend struct{}

func (startupFixtureBackend) Close() error { return nil }
func (startupFixtureBackend) Call(_ context.Context, method string, _ json.RawMessage) (json.RawMessage, *rpcError) {
	switch method {
	case "status":
		// Keep the test local by avoiding the disconnected public-IP lookup.
		return json.RawMessage(`{"state":"connecting"}`), nil
	case "capabilities":
		return json.RawMessage(`{"available":true,"windowsNative":true}`), nil
	default:
		return json.RawMessage("null"), nil
	}
}

func TestInstalledWebViewRendersConnectionStartup(t *testing.T) {
	if os.Getenv("RAAH_WEBVIEW_STARTUP_TEST") != "1" {
		t.Skip("requires WebView2 and an interactive Windows session")
	}
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	if version, err := webviewloader.GetInstalledVersion(); version == "" || err != nil {
		t.Fatalf("WebView2 Runtime unavailable: %q (%v)", version, err)
	} else {
		t.Logf("WebView2 Runtime %s", version)
	}

	assets, err := fs.Sub(webBundle, "web")
	if err != nil {
		t.Fatal(err)
	}
	listener, err := loopbackListener()
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	host, err := newDesktopHost(startupFixtureBackend{}, assets, listener.Addr().String(), nil)
	if err != nil {
		t.Fatal(err)
	}
	server := &http.Server{Handler: host, ReadHeaderTimeout: 5 * time.Second}
	defer server.Close()
	go server.Serve(listener)

	window := newRaahWindow(t.TempDir())
	if window == nil {
		t.Fatal("could not initialize the WebView2 controller")
	}
	hwnd := uintptr(window.Window())
	defer user32.NewProc("DestroyWindow").Call(hwnd)
	windowVisible := func() bool {
		visible, _, _ := user32.NewProc("IsWindowVisible").Call(hwnd)
		return visible != 0
	}
	if !windowVisible() {
		t.Fatal("the window is hidden when the interface would navigate")
	}
	type frame struct {
		Visible bool
		Width   float64
		Height  float64
	}
	var frames []frame
	var initialCenter, initialTop, readyTop uintptr
	var documentColor string
	sample := func() (center, top uintptr) {
		dwmFlush := windows.NewLazySystemDLL("dwmapi.dll").NewProc("DwmFlush")
		if dwmFlush.Find() == nil {
			dwmFlush.Call()
		}
		var bounds captionRect
		user32.NewProc("GetWindowRect").Call(hwnd, uintptr(unsafe.Pointer(&bounds)))
		dc, _, _ := user32.NewProc("GetDC").Call(0)
		if dc == 0 {
			return ^uintptr(0), ^uintptr(0)
		}
		defer user32.NewProc("ReleaseDC").Call(0, dc)
		getPixel := windows.NewLazySystemDLL("gdi32.dll").NewProc("GetPixel")
		x := uintptr((bounds.left + bounds.right) / 2)
		center, _, _ = getPixel.Call(dc, x, uintptr((bounds.top+bounds.bottom)/2))
		top, _, _ = getPixel.Call(dc, x, uintptr(bounds.top+2))
		return
	}
	report := func(visible bool, width, height float64, background string) {
		frames = append(frames, frame{visible, width, height})
		switch len(frames) {
		case 1:
			documentColor = background
			_, readyTop = sample()
			window.Dispatch(func() {
				show := user32.NewProc("ShowWindow")
				show.Call(hwnd, 0) // Simulate hiding to the tray.
				show.Call(hwnd, 9) // SW_RESTORE, as used by the tray.
				window.Eval("window.reportSurface()")
			})
		case 2:
			window.Terminate()
		}
	}
	if err := window.Bind("recordRaahFrame", report); err != nil {
		t.Fatal(err)
	}
	window.Init(`
		window.reportSurface = () => requestAnimationFrame(() => requestAnimationFrame(() => {
			const view = document.querySelector('flutter-view');
			const bounds = view?.getBoundingClientRect();
			window.recordRaahFrame(document.visibilityState === 'visible', bounds?.width ?? 0, bounds?.height ?? 0, getComputedStyle(document.body).backgroundColor);
		}));
		window.addEventListener('flutter-first-frame', window.reportSurface, {once: true});
	`)
	timeout := time.AfterFunc(45*time.Second, func() { window.Dispatch(window.Terminate) })
	defer timeout.Stop()
	// Sample the exposed WebView2 surface before HTML or Flutter can paint.
	window.Dispatch(func() {
		user32.NewProc("SetForegroundWindow").Call(hwnd)
		initialCenter, initialTop = sample()
		window.Navigate(host.URL())
	})
	window.Run()
	if documentColor != "rgb(16, 22, 31)" {
		t.Errorf("document background = %q", documentColor)
	}
	for _, pixel := range []struct {
		label string
		color uintptr
	}{{"before navigation", initialCenter}, {"top edge before navigation", initialTop}, {"top edge after Flutter", readyTop}} {
		t.Logf("%s: COLORREF %#08x", pixel.label, pixel.color)
		if pixel.color == ^uintptr(0) || pixel.color&0xff > 65 ||
			(pixel.color>>8)&0xff > 65 || (pixel.color>>16)&0xff > 65 {
			t.Errorf("expected a dark pixel %s, got %#08x", pixel.label, pixel.color)
		}
	}

	if len(frames) != 2 {
		t.Fatalf("expected a Flutter frame at startup and after restore, got %+v", frames)
	}
	for index, f := range frames {
		if !f.Visible || f.Width < minimumClientWidth || f.Height < minimumClientHeight {
			t.Fatalf("invalid WebView2 viewport for frame %d: %+v", index+1, f)
		}
		t.Logf("visible Flutter surface %d: %.0f × %.0f", index+1, f.Width, f.Height)
	}
}
