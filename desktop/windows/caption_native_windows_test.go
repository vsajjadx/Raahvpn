//go:build windows

package main

import (
	"runtime"
	"testing"
	"unsafe"

	"golang.org/x/sys/windows"
)

func TestCustomCaptionRemainsOwnerAfterNativeFrameUpdates(t *testing.T) {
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
	installCustomCaption(hwnd, func(_, _ int) {
		resized = true
		style, _, _ := getStyle.Call(hwnd, styleIndex)
		// WebView2 HintMin restores WS_MAXIMIZEBOX on DPI changes.
		setStyle.Call(hwnd, styleIndex, style|0x00010000)
	})
	if !customCaptionInstalled(hwnd) {
		t.Fatal("custom caption was not installed")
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
	// Apply a second frame change after trying to restore all the native styles.
	setPos.Call(hwnd, 0, 0, 0, 0, 0, 0x37)
	state := customCaptionState(hwnd)
	geometry, bounds, ok := state.geometry()
	if !ok {
		t.Fatal("could not read caption geometry")
	}
	for _, button := range []captionRect{geometry.minimize, geometry.close} {
		x := bounds.left + (button.left+button.right)/2
		y := bounds.top + (button.top+button.bottom)/2
		point := uintptr(uint16(x)) | uintptr(uint16(y))<<16
		hit, _, _ := send.Call(hwnd, 0x0084, 0, point) // WM_NCHITTEST
		if hit != hitCaption {
			t.Fatalf("stock button hit escaped the custom caption: %d", hit)
		}
		send.Call(hwnd, 0x00a0, hit, point) // WM_NCMOUSEMOVE
	}
	assertCustomStyle()
}
