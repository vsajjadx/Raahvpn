//go:build windows

package main

import (
	"unsafe"

	webview2 "github.com/jchv/go-webview2"
	"golang.org/x/sys/windows"
)

const (
	// The compact dashboard dimensions are client-area logical pixels. Windows
	// adds its native frame; the window can still be resized.
	compactClientWidth  = 368
	compactClientHeight = 384
	minimumClientWidth  = 338
	minimumClientHeight = 245
)

type nativeRect = captionRect

type nativeMonitorInfo struct {
	size    uint32
	monitor nativeRect
	work    nativeRect
	flags   uint32
}

func windowDPI(hwnd uintptr) uint32 {
	getDPI := user32.NewProc("GetDpiForWindow")
	if getDPI.Find() == nil {
		dpi, _, _ := getDPI.Call(hwnd)
		if dpi >= 72 && dpi <= 768 {
			return uint32(dpi)
		}
	}
	return 96
}

func outerWindowSize(hwnd uintptr, width, height int, dpi uint32) (int, int) {
	rect := nativeRect{right: physicalPixels(width, dpi), bottom: physicalPixels(height, dpi)}
	style, _, _ := user32.NewProc("GetWindowLongW").Call(hwnd, ^uintptr(15))   // GWL_STYLE = -16
	exStyle, _, _ := user32.NewProc("GetWindowLongW").Call(hwnd, ^uintptr(19)) // GWL_EXSTYLE = -20
	adjust := user32.NewProc("AdjustWindowRectExForDpi")
	var ok uintptr
	if adjust.Find() == nil {
		ok, _, _ = adjust.Call(uintptr(unsafe.Pointer(&rect)), uintptr(uint32(style)), 0, uintptr(uint32(exStyle)), uintptr(dpi))
	} else {
		ok, _, _ = user32.NewProc("AdjustWindowRectEx").Call(uintptr(unsafe.Pointer(&rect)), uintptr(uint32(style)), 0, uintptr(uint32(exStyle)))
	}
	if ok == 0 {
		// A failed optional geometry call must not prevent opening the window.
		extraHeight := 39
		if customCaptionInstalled(hwnd) {
			extraHeight = 16 + captionHeightDIP
		}
		return int(physicalPixels(width+16, dpi)), int(physicalPixels(height+extraHeight, dpi))
	}
	captionDelta := int32(0)
	if customCaptionInstalled(hwnd) {
		captionDelta = physicalPixels(captionHeightDIP, dpi)
	}
	return int(rect.right - rect.left), int(rect.bottom - rect.top + captionDelta)
}

func configureCompactWindow(window webview2.WebView) {
	hwnd := uintptr(window.Window())
	installCustomCaption(hwnd, func(width, height int) {
		window.SetSize(width, height, webview2.HintMin)
	})
	dpi := windowDPI(hwnd)
	minimumWidth, minimumHeight := outerWindowSize(hwnd, minimumClientWidth, minimumClientHeight, dpi)
	// Keep the resize frame and remove the system maximize controls.
	window.SetSize(minimumWidth, minimumHeight, webview2.HintMin)
	styleIndex := ^uintptr(15) // GWL_STYLE
	style, _, _ := user32.NewProc("GetWindowLongW").Call(hwnd, styleIndex)
	const maximizeBox = uintptr(0x00010000) // WS_MAXIMIZEBOX
	_, _, _ = user32.NewProc("SetWindowLongW").Call(hwnd, styleIndex, style&^maximizeBox)
	menu, _, _ := user32.NewProc("GetSystemMenu").Call(hwnd, 0)
	if menu != 0 {
		_, _, _ = user32.NewProc("DeleteMenu").Call(menu, 0xf030, 0) // SC_MAXIMIZE, MF_BYCOMMAND
	}
	width, height := outerWindowSize(hwnd, compactClientWidth, compactClientHeight, dpi)
	darkNativeTitleBar(hwnd)
	flags := uintptr(0x0004 | 0x0010 | 0x0020) // no Z-order change/activation, refresh frame
	var x, y int32
	monitor, _, _ := user32.NewProc("MonitorFromWindow").Call(hwnd, 2) // nearest monitor
	info := nativeMonitorInfo{size: uint32(unsafe.Sizeof(nativeMonitorInfo{}))}
	ok, _, _ := user32.NewProc("GetMonitorInfoW").Call(monitor, uintptr(unsafe.Pointer(&info)))
	if monitor != 0 && ok != 0 {
		x = info.work.left + (info.work.right-info.work.left-int32(width))/2
		y = info.work.top + (info.work.bottom-info.work.top-int32(height))/2
	} else {
		flags |= 0x0002 // keep the position selected by the library
	}
	_, _, _ = user32.NewProc("SetWindowPos").Call(hwnd, 0, uintptr(x), uintptr(y), uintptr(width), uintptr(height), flags)
}

func darkNativeTitleBar(hwnd uintptr) {
	if nativeHighContrastEnabled() {
		return
	}
	setAttribute := windows.NewLazySystemDLL("dwmapi.dll").NewProc("DwmSetWindowAttribute")
	if setAttribute.Find() != nil {
		return
	}
	enabled := int32(1)
	result, _, _ := setAttribute.Call(hwnd, 20, uintptr(unsafe.Pointer(&enabled)), unsafe.Sizeof(enabled))
	if result != 0 {
		// Windows 10 builds before 20H1 used attribute 19. Unsupported values
		// simply return an HRESULT; native controls remain fully functional.
		_, _, _ = setAttribute.Call(hwnd, 19, uintptr(unsafe.Pointer(&enabled)), unsafe.Sizeof(enabled))
	}
}
