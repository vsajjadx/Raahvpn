//go:build windows

package main

import (
	"sync"
	"unsafe"

	"golang.org/x/sys/windows"
)

const (
	frameSubclassID       = 0x52414148
	windowControlMessage  = 0x804b // WM_APP + 75
	moveWindowControl     = 1
	minimizeWindowControl = 2
	closeWindowControl    = 3
)

var (
	frameControls  = windows.NewLazySystemDLL("comctl32.dll")
	frameMemory    = kernel32.NewProc("RtlMoveMemory")
	frameGDI       = windows.NewLazySystemDLL("gdi32.dll")
	windowFramesMu sync.Mutex
	windowFrames   = map[uintptr]*windowFrame{}
	frameCallback  uintptr
)

func init() { frameCallback = windows.NewCallback(windowFrameProc) }

type windowFrame struct {
	hwnd                                      uintptr
	setMinimumSize                            func(int, int)
	regionWidth, regionHeight, regionDiameter int32
}

func findWindowFrame(hwnd uintptr) *windowFrame {
	windowFramesMu.Lock()
	defer windowFramesMu.Unlock()
	return windowFrames[hwnd]
}

func installWindowFrame(hwnd uintptr, setMinimumSize func(int, int)) {
	if findWindowFrame(hwnd) != nil {
		return
	}
	subclass := frameControls.NewProc("SetWindowSubclass")
	if subclass.Find() != nil || frameMemory.Find() != nil ||
		frameControls.NewProc("DefSubclassProc").Find() != nil ||
		frameControls.NewProc("RemoveWindowSubclass").Find() != nil {
		return
	}
	ok, _, _ := subclass.Call(hwnd, frameCallback, frameSubclassID, 0)
	if ok == 0 {
		return
	}
	windowFramesMu.Lock()
	windowFrames[hwnd] = &windowFrame{hwnd: hwnd, setMinimumSize: setMinimumSize}
	windowFramesMu.Unlock()
	const index = ^uintptr(15) // GWL_STYLE
	getStyle := user32.NewProc("GetWindowLongW")
	style, _, _ := getStyle.Call(hwnd, index)
	user32.NewProc("SetWindowLongW").Call(hwnd, index, uintptr(customCaptionStyle(uint32(style))))
	applied, _, _ := getStyle.Call(hwnd, index)
	if uint32(applied)&nativeCaptionStyles != 0 {
		removeWindowFrame(hwnd)
	}
}

func removeWindowFrame(hwnd uintptr) {
	frameControls.NewProc("RemoveWindowSubclass").Call(hwnd, frameCallback, frameSubclassID)
	windowFramesMu.Lock()
	delete(windowFrames, hwnd)
	windowFramesMu.Unlock()
}

func frameDefault(hwnd, msg, wParam, lParam uintptr) uintptr {
	result, _, _ := frameControls.NewProc("DefSubclassProc").Call(hwnd, msg, wParam, lParam)
	return result
}

func postWindowControl(hwnd uintptr, action string) bool {
	if findWindowFrame(hwnd) == nil {
		return false
	}
	var command uintptr
	switch action {
	case "move":
		command = moveWindowControl
	case "minimize":
		command = minimizeWindowControl
	case "close":
		command = closeWindowControl
	default:
		return false
	}
	result, _, _ := user32.NewProc("PostMessageW").Call(hwnd, windowControlMessage, command, 0)
	return result != 0
}

func windowFrameProc(hwnd, msg, wParam, lParam, id, ref uintptr) uintptr {
	frame := findWindowFrame(hwnd)
	if frame == nil {
		return frameDefault(hwnd, msg, wParam, lParam)
	}
	switch msg {
	case 0x007c: // WM_STYLECHANGING
		if int32(wParam) == -16 && lParam != 0 { // GWL_STYLE
			var styles [2]uint32 // STYLESTRUCT: styleOld, styleNew
			frameMemory.Call(uintptr(unsafe.Pointer(&styles)), lParam, unsafe.Sizeof(styles))
			styles[1] = customCaptionStyle(styles[1]) // WebView2 HintMin restores WS_MAXIMIZEBOX.
			frameMemory.Call(lParam, uintptr(unsafe.Pointer(&styles)), unsafe.Sizeof(styles))
		}
	case 0x0083: // WM_NCCALCSIZE
		// The entire visible surface belongs to WebView2. Preserve the
		// input rectangle so USER32 has no rim to paint.
		if lParam != 0 {
			return 0
		}
	case 0x0086: // WM_NCACTIVATE
		return frameDefault(hwnd, msg, wParam, ^uintptr(0))
	case 0x0084: // WM_NCHITTEST
		var bounds captionRect
		ok, _, _ := user32.NewProc("GetWindowRect").Call(hwnd, uintptr(unsafe.Pointer(&bounds)))
		x, y := int32(int16(lParam)), int32(int16(lParam>>16))
		if ok != 0 {
			edge := physicalPixels(5, windowDPI(hwnd))
			if hit := clientResizeHit(bounds, x, y, edge); hit != 0 {
				return uintptr(hit)
			}
		}
		return frameDefault(hwnd, msg, wParam, lParam)
	case 0x0005: // WM_SIZE
		result := frameDefault(hwnd, msg, wParam, lParam)
		if wParam != 1 { // SIZE_MINIMIZED
			frame.roundWindow()
		}
		return result
	case windowControlMessage:
		frame.control(wParam)
		return 0
	case 0x0112: // WM_SYSCOMMAND
		switch wParam & 0xfff0 {
		case 0xf030: // SC_MAXIMIZE
			return 0
		case 0xf060: // SC_CLOSE
			frame.control(closeWindowControl)
			return 0
		case 0xf020: // SC_MINIMIZE
			frame.control(minimizeWindowControl)
			return 0
		case 0xf100: // SC_KEYMENU (Alt+Space)
			if lParam == ' ' {
				frame.menu()
				return 0
			}
		}
	case 0x0104: // WM_SYSKEYDOWN
		if lParam&(1<<29) != 0 { // Alt down
			switch wParam {
			case 0x73: // VK_F4
				frame.control(closeWindowControl)
				return 0
			case 0x20: // VK_SPACE
				frame.menu()
				return 0
			}
		}
	case 0x0106: // WM_SYSCHAR
		if wParam == ' ' && lParam&(1<<29) != 0 {
			return 0
		}
	case 0x02e0: // WM_DPICHANGED
		result := frameDefault(hwnd, msg, wParam, lParam)
		dpi := uint32(wParam & 0xffff)
		if dpi < 72 || dpi > 768 {
			dpi = windowDPI(hwnd)
		}
		width, height := outerWindowSize(hwnd, minimumClientWidth, minimumClientHeight, dpi)
		frame.setMinimumSize(width, height)
		if lParam != 0 {
			var rect captionRect
			frameMemory.Call(uintptr(unsafe.Pointer(&rect)), lParam, unsafe.Sizeof(rect))
			user32.NewProc("SetWindowPos").Call(hwnd, 0, uintptr(rect.left), uintptr(rect.top), uintptr(rect.right-rect.left), uintptr(rect.bottom-rect.top), 0x34)
		}
		return result
	case 0x0082: // WM_NCDESTROY
		removeWindowFrame(hwnd)
	}
	return frameDefault(hwnd, msg, wParam, lParam)
}

func (f *windowFrame) roundWindow() {
	var bounds captionRect
	ok, _, _ := user32.NewProc("GetWindowRect").Call(f.hwnd, uintptr(unsafe.Pointer(&bounds)))
	width, height := bounds.right-bounds.left, bounds.bottom-bounds.top
	diameter := physicalPixels(16, windowDPI(f.hwnd))
	if ok == 0 || width <= 0 || height <= 0 ||
		(width == f.regionWidth && height == f.regionHeight && diameter == f.regionDiameter) {
		return
	}
	region, _, _ := frameGDI.NewProc("CreateRoundRectRgn").Call(
		0, 0, uintptr(width), uintptr(height), uintptr(diameter), uintptr(diameter),
	)
	if region == 0 {
		return
	}
	// Use a real clip region because Windows can ignore its preferred
	// corner style for fully custom frames or on some graphics setups.
	f.regionWidth, f.regionHeight, f.regionDiameter = width, height, diameter
	if result, _, _ := user32.NewProc("SetWindowRgn").Call(f.hwnd, region, 1); result == 0 {
		frameGDI.NewProc("DeleteObject").Call(region)
		f.regionWidth, f.regionHeight, f.regionDiameter = 0, 0, 0
	}
}

func (f *windowFrame) control(command uintptr) {
	switch command {
	case closeWindowControl:
		// WM_CLOSE goes through the existing close-to-tray subclass.
		user32.NewProc("PostMessageW").Call(f.hwnd, 0x0010, 0, 0)
	case minimizeWindowControl:
		user32.NewProc("ShowWindow").Call(f.hwnd, 6) // SW_MINIMIZE
	case moveWindowControl:
		// The authenticated request is asynchronous. Do not begin a move
		// if the user released the mouse or left the toolbar in the meantime.
		pressed, _, _ := user32.NewProc("GetAsyncKeyState").Call(1) // VK_LBUTTON
		var cursor captionPoint
		gotCursor, _, _ := user32.NewProc("GetCursorPos").Call(uintptr(unsafe.Pointer(&cursor)))
		client := cursor
		converted, _, _ := user32.NewProc("ScreenToClient").Call(f.hwnd, uintptr(unsafe.Pointer(&client)))
		var bounds captionRect
		gotBounds, _, _ := user32.NewProc("GetClientRect").Call(f.hwnd, uintptr(unsafe.Pointer(&bounds)))
		if pressed&0x8000 == 0 || gotCursor == 0 || converted == 0 || gotBounds == 0 ||
			client.x < 0 || client.x >= bounds.right || client.y < 0 || client.y >= physicalPixels(44, windowDPI(f.hwnd)) {
			return
		}
		user32.NewProc("ReleaseCapture").Call()
		point := uintptr(uint16(cursor.x)) | uintptr(uint16(cursor.y))<<16
		user32.NewProc("SendMessageW").Call(f.hwnd, 0x00a1, 2, point) // WM_NCLBUTTONDOWN, HTCAPTION
	}
}

func (f *windowFrame) menu() {
	origin := captionPoint{}
	ok, _, _ := user32.NewProc("ClientToScreen").Call(f.hwnd, uintptr(unsafe.Pointer(&origin)))
	if ok == 0 {
		return
	}
	menu, _, _ := user32.NewProc("CreatePopupMenu").Call()
	if menu == 0 {
		return
	}
	defer user32.NewProc("DestroyMenu").Call(menu)
	type menuItem struct {
		label   string
		command uintptr
	}
	items := []menuItem{{"Move", 0xf010}, {"Size", 0xf000}, {"Minimize", 0xf020}, {"Close", 0xf060}}
	trayStatesMu.Lock()
	hasTray := trayStates[f.hwnd] != nil
	trayStatesMu.Unlock()
	if hasTray {
		items = append(items, menuItem{"Exit Raah VPN", trayExitSystemCommand})
	}
	appendMenu := user32.NewProc("AppendMenuW")
	for _, item := range items {
		label, _ := windows.UTF16PtrFromString(item.label)
		appendMenu.Call(menu, 0, item.command, uintptr(unsafe.Pointer(label)))
	}
	command, _, _ := user32.NewProc("TrackPopupMenu").Call(
		menu, 0x100|2, uintptr(origin.x), uintptr(origin.y), 0, f.hwnd, 0,
	)
	if command != 0 {
		user32.NewProc("PostMessageW").Call(f.hwnd, 0x0112, command, 0)
	}
}
