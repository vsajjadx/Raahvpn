//go:build windows

package main

import (
	"runtime"
	"testing"
	"unsafe"

	"golang.org/x/sys/windows"
)

func TestWindowFrameStaysCaptionlessWithClientControls(t *testing.T) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	class, err := windows.UTF16PtrFromString("Static")
	if err != nil {
		t.Fatal(err)
	}
	hwnd, _, err := user32.NewProc("CreateWindowExW").Call(
		0, uintptr(unsafe.Pointer(class)), 0, 0xcf0000, 80, 80, 400, 450, 0, 0, 0, 0,
	)
	if hwnd == 0 {
		t.Fatalf("create test window: %v", err)
	}
	defer user32.NewProc("DestroyWindow").Call(hwnd)

	const styleIndex = ^uintptr(15) // GWL_STYLE
	getStyle := user32.NewProc("GetWindowLongW")
	setStyle := user32.NewProc("SetWindowLongW")
	send := user32.NewProc("SendMessageW")
	setPos := user32.NewProc("SetWindowPos")
	resized := false
	installWindowFrame(hwnd, func(_, _ int) {
		resized = true
		style, _, _ := getStyle.Call(hwnd, styleIndex)
		// WebView2 HintMin restores WS_MAXIMIZEBOX on DPI changes.
		setStyle.Call(hwnd, styleIndex, style|0x00010000)
	})
	if findWindowFrame(hwnd) == nil {
		t.Fatal("client frame was not installed")
	}
	assertCustomStyle := func() {
		t.Helper()
		style, _, _ := getStyle.Call(hwnd, styleIndex)
		if uint32(style)&nativeCaptionStyles != 0 || style&0x00040000 == 0 {
			t.Fatalf("expected caption-free resizable window, got style %#08x", style)
		}
	}
	assertCustomStyle()

	setPos.Call(hwnd, 0, 0, 0, 0, 0, 0x37) // SWP_FRAMECHANGED, keep position and size
	send.Call(hwnd, 0x0086, 1, 0)          // WM_NCACTIVATE
	send.Call(hwnd, 0x031a, 0, 0)          // WM_THEMECHANGED
	send.Call(hwnd, 0x02e0, 120, 0)        // WM_DPICHANGED
	if !resized {
		t.Fatal("DPI update did not run WebView2 minimum-size callback")
	}
	setStyle.Call(hwnd, styleIndex, 0xcf0000)
	assertCustomStyle()
	// Reapplying frame geometry leaves the usable client area free of a title bar.
	setPos.Call(hwnd, 0, 0, 0, 0, 0, 0x37)
	var rect captionRect
	user32.NewProc("GetClientRect").Call(hwnd, uintptr(unsafe.Pointer(&rect)))
	wantWidth, wantHeight := outerWindowSize(hwnd, int(rect.right), int(rect.bottom), windowDPI(hwnd))
	var clientOrigin captionPoint
	user32.NewProc("ClientToScreen").Call(hwnd, uintptr(unsafe.Pointer(&clientOrigin)))
	var outer captionRect
	user32.NewProc("GetWindowRect").Call(hwnd, uintptr(unsafe.Pointer(&outer)))
	if dw, dh := wantWidth-int(outer.right-outer.left), wantHeight-int(outer.bottom-outer.top); dw < -2 || dw > 2 || dh < -2 || dh > 2 {
		t.Fatalf("unexpected reserved space outside the client area: %d x %d", dw, dh)
	}
	if clientOrigin.y != outer.top {
		t.Fatalf("top resize frame still occupies %d pixels", clientOrigin.y-outer.top)
	}
	point := uintptr(uint16(outer.left+(outer.right-outer.left)/2)) | uintptr(uint16(outer.top+2))<<16
	if hit, _, _ := send.Call(hwnd, 0x0084, 0, point); hit != 12 {
		t.Fatalf("top edge lost its resize hit: %d", hit)
	}
	send.Call(hwnd, windowControlMessage, minimizeWindowControl, 0)
	if iconic, _, _ := user32.NewProc("IsIconic").Call(hwnd); iconic == 0 {
		t.Fatal("client minimize command did not minimize the window")
	}
	user32.NewProc("ShowWindow").Call(hwnd, 9) // SW_RESTORE
	send.Call(hwnd, windowControlMessage, closeWindowControl, 0)
	var message [8]uintptr
	if found, _, _ := user32.NewProc("PeekMessageW").Call(uintptr(unsafe.Pointer(&message[0])), hwnd, 0x0010, 0x0010, 1); found == 0 {
		t.Fatal("client close command did not post WM_CLOSE")
	}
}
