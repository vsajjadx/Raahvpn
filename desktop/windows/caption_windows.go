//go:build windows

package main

import (
	"sync"
	"unsafe"

	"golang.org/x/sys/windows"
)

var (
	captionControls = windows.NewLazySystemDLL("comctl32.dll")
	captionDWM      = windows.NewLazySystemDLL("dwmapi.dll")
	captionGDI      = windows.NewLazySystemDLL("gdi32.dll")
	captionMemory   = kernel32.NewProc("RtlMoveMemory")
	captionStatesMu sync.Mutex
	captionStates   = map[uintptr]*nativeCaption{}
	captionCallback uintptr
)

func init() { captionCallback = windows.NewCallback(captionWindowProc) }

const captionSubclassID = 0x52414148 // RAAH

type nativeCaption struct {
	hwnd           uintptr
	setMinimumSize func(int, int)
	enabled        bool
	hover, pressed int32
}

func customCaptionState(hwnd uintptr) *nativeCaption {
	captionStatesMu.Lock()
	defer captionStatesMu.Unlock()
	return captionStates[hwnd]
}

func customCaptionInstalled(hwnd uintptr) bool {
	state := customCaptionState(hwnd)
	return state != nil && state.enabled
}

func installCustomCaption(hwnd uintptr, setMinimumSize func(int, int)) {
	if customCaptionState(hwnd) != nil || nativeHighContrastEnabled() {
		return
	}
	setSubclass := captionControls.NewProc("SetWindowSubclass")
	defSubclass := captionControls.NewProc("DefSubclassProc")
	removeSubclass := captionControls.NewProc("RemoveWindowSubclass")
	setDWM := captionDWM.NewProc("DwmSetWindowAttribute")
	if setSubclass.Find() != nil || defSubclass.Find() != nil || removeSubclass.Find() != nil || captionMemory.Find() != nil {
		return
	}
	state := &nativeCaption{hwnd: hwnd, setMinimumSize: setMinimumSize}
	captionStatesMu.Lock()
	captionStates[hwnd] = state
	captionStatesMu.Unlock()
	ok, _, _ := setSubclass.Call(hwnd, captionCallback, captionSubclassID, 0)
	if ok == 0 {
		captionStatesMu.Lock()
		delete(captionStates, hwnd)
		captionStatesMu.Unlock()
		return
	}
	const styleIndex = ^uintptr(15) // GWL_STYLE
	getStyle := user32.NewProc("GetWindowLongW")
	setStyle := user32.NewProc("SetWindowLongW")
	style, _, _ := getStyle.Call(hwnd, styleIndex)
	// Enable the subclass before the style update so re-entrant style messages
	// and later WebView2 SetSize calls cannot restore the stock buttons.
	state.enabled = true
	setStyle.Call(hwnd, styleIndex, uintptr(customCaptionStyle(uint32(style))))
	applied, _, _ := getStyle.Call(hwnd, styleIndex)
	if uint32(applied)&nativeCaptionStyles != 0 {
		state.enabled = false
		removeSubclass.Call(hwnd, captionCallback, captionSubclassID)
		captionStatesMu.Lock()
		delete(captionStates, hwnd)
		captionStatesMu.Unlock()
		return
	}
	// The style removes the stock title and buttons even if DWM composition or
	// theme state changes. Disable its optional non-client rendering as well.
	policy := int32(1) // DWMNCRP_DISABLED, DWMWA_NCRENDERING_POLICY
	if setDWM.Find() == nil {
		setDWM.Call(hwnd, 2, uintptr(unsafe.Pointer(&policy)), unsafe.Sizeof(policy))
	}
}

func nativeHighContrastEnabled() bool {
	value := struct {
		size, flags uint32
		scheme      *uint16
	}{}
	value.size = uint32(unsafe.Sizeof(value))
	ok, _, _ := user32.NewProc("SystemParametersInfoW").Call(0x0042, uintptr(value.size), uintptr(unsafe.Pointer(&value)), 0)
	return ok != 0 && value.flags&1 != 0
}

// LPARAM points to OS-owned memory, not the Go heap. Copy only the leading
// RECT via the Win32 memory routine; NCCALCSIZE's remaining fields stay intact.
func readCaptionRect(address uintptr) (rect captionRect) {
	_, _, _ = captionMemory.Call(uintptr(unsafe.Pointer(&rect)), address, unsafe.Sizeof(rect))
	return rect
}

func writeCaptionRect(address uintptr, rect *captionRect) {
	_, _, _ = captionMemory.Call(address, uintptr(unsafe.Pointer(rect)), unsafe.Sizeof(*rect))
}

func captionDefault(hwnd, msg, wParam, lParam uintptr) uintptr {
	result, _, _ := captionControls.NewProc("DefSubclassProc").Call(hwnd, msg, wParam, lParam)
	return result
}

func captionWindowProc(hwnd, msg, wParam, lParam, id, ref uintptr) uintptr {
	state := customCaptionState(hwnd)
	if state == nil || !state.enabled {
		return captionDefault(hwnd, msg, wParam, lParam)
	}
	switch msg {
	case 0x007c: // WM_STYLECHANGING
		if int32(wParam) == -16 && lParam != 0 { // GWL_STYLE
			var styles [2]uint32 // STYLESTRUCT: styleOld, styleNew
			captionMemory.Call(uintptr(unsafe.Pointer(&styles)), lParam, unsafe.Sizeof(styles))
			styles[1] = customCaptionStyle(styles[1])
			captionMemory.Call(lParam, uintptr(unsafe.Pointer(&styles)), unsafe.Sizeof(styles))
		}
	case 0x0112: // WM_SYSCOMMAND
		switch wParam & 0xfff0 {
		case 0xf030: // SC_MAXIMIZE
			return 0
		case 0xf060: // SC_CLOSE
			state.command(hitClose)
			return 0
		case 0xf020: // SC_MINIMIZE
			state.command(hitMinimize)
			return 0
		case 0xf100: // SC_KEYMENU (Alt+Space)
			if lParam == ' ' {
				state.menu()
				return 0
			}
		}
	case 0x0104: // WM_SYSKEYDOWN
		if lParam&(1<<29) != 0 { // Alt context bit
			switch wParam {
			case 0x73: // VK_F4
				state.command(hitClose)
				return 0
			case 0x20: // VK_SPACE
				state.menu()
				return 0
			}
		}
	case 0x0106: // WM_SYSCHAR
		if wParam == ' ' && lParam&(1<<29) != 0 {
			return 0
		}
	case 0x0083: // WM_NCCALCSIZE: both forms begin with their new client RECT.
		result := captionDefault(hwnd, msg, wParam, lParam)
		if lParam != 0 {
			rect := readCaptionRect(lParam)
			rect.top += physicalPixels(captionHeightDIP, windowDPI(hwnd))
			if rect.top > rect.bottom {
				rect.top = rect.bottom
			}
			writeCaptionRect(lParam, &rect)
		}
		// The client origin changed, so do not reuse stale WVR_VALIDRECTS.
		return result &^ uintptr(0x0400)
	case 0x0085: // WM_NCPAINT
		state.paint()
		return 0
	case 0x0086: // WM_NCACTIVATE: preserve native activation, then repaint ours.
		result := captionDefault(hwnd, msg, wParam, ^uintptr(0)) // suppress stock NC repaint
		state.paint()
		return result
	case 0x0084: // WM_NCHITTEST
		native := int32(captionDefault(hwnd, msg, wParam, lParam))
		zoomed, _, _ := user32.NewProc("IsZoomed").Call(hwnd)
		if nativeResizeHit(native, zoomed != 0) {
			return uintptr(native)
		}
		if state.hit(screenMousePoint(lParam)) != 0 {
			// The subclass handles its button rectangles internally. Returning
			// HTMINBUTTON or HTCLOSE would invite stock non-client painting.
			return hitCaption
		}
		return uintptr(native)
	case 0x00a0: // WM_NCMOUSEMOVE
		state.updateHover(state.hit(screenMousePoint(lParam)))
		track := struct {
			size, flags uint32
			hwnd        uintptr
			hoverTime   uint32
		}{hwnd: hwnd, flags: 0x12} // LEAVE|NONCLIENT
		track.size = uint32(unsafe.Sizeof(track))
		_, _, _ = user32.NewProc("TrackMouseEvent").Call(uintptr(unsafe.Pointer(&track)))
		if wParam == hitCaption {
			return 0
		}
	case 0x02a2: // WM_NCMOUSELEAVE
		state.updateHover(0)
	case 0x00a3: // WM_NCLBUTTONDBLCLK
		if wParam == hitCaption {
			return 0
		}
	case 0x00a5: // WM_NCRBUTTONUP
		if wParam == hitCaption {
			state.menu()
			return 0
		}
	case 0x00a1: // WM_NCLBUTTONDOWN
		hit := state.hit(screenMousePoint(lParam))
		if hit == hitSystemMenu {
			state.menu()
			return 0
		}
		if captionButton(hit) {
			state.pressed = hit
			state.hover = hit
			_, _, _ = user32.NewProc("SetCapture").Call(hwnd)
			state.paint()
			return 0
		}
	case 0x0200: // WM_MOUSEMOVE while our caption button owns capture.
		if state.pressed != 0 {
			state.updateHover(state.hit(state.clientMousePoint(lParam)))
			return 0
		}
	case 0x0202, 0x00a2: // WM_LBUTTONUP / WM_NCLBUTTONUP
		if state.pressed != 0 {
			point := screenMousePoint(lParam)
			if msg == 0x0202 {
				point = state.clientMousePoint(lParam)
			}
			pressed := state.pressed
			state.pressed = 0
			hit := state.hit(point)
			state.updateHover(hit)
			_, _, _ = user32.NewProc("ReleaseCapture").Call()
			state.paint()
			if hit == pressed {
				state.command(pressed)
			}
			return 0
		}
	case 0x0215, 0x001f: // WM_CAPTURECHANGED / WM_CANCELMODE
		if state.pressed != 0 {
			state.pressed = 0
			state.hover = 0
			state.paint()
		}
	case 0x02e0: // WM_DPICHANGED: suggested bounds preserve the current monitor.
		result := captionDefault(hwnd, msg, wParam, lParam)
		dpi := uint32(wParam & 0xffff)
		if dpi < 72 || dpi > 768 {
			dpi = windowDPI(hwnd)
		}
		minimumWidth, minimumHeight := outerWindowSize(hwnd, minimumClientWidth, minimumClientHeight, dpi)
		state.setMinimumSize(minimumWidth, minimumHeight)
		if lParam != 0 {
			r := readCaptionRect(lParam)
			_, _, _ = user32.NewProc("SetWindowPos").Call(hwnd, 0, uintptr(r.left), uintptr(r.top), uintptr(r.right-r.left), uintptr(r.bottom-r.top), 0x34)
		}
		state.paint()
		return result
	case 0x0005, 0x000c, 0x031a: // WM_SIZE / WM_SETTEXT / WM_THEMECHANGED
		result := captionDefault(hwnd, msg, wParam, lParam)
		state.paint()
		return result
	case 0x0082: // WM_NCDESTROY: let the existing WM_CLOSE/WM_DESTROY loop finish.
		_, _, _ = captionControls.NewProc("RemoveWindowSubclass").Call(hwnd, captionCallback, captionSubclassID)
		captionStatesMu.Lock()
		delete(captionStates, hwnd)
		captionStatesMu.Unlock()
		return captionDefault(hwnd, msg, wParam, lParam)
	}
	return captionDefault(hwnd, msg, wParam, lParam)
}

func captionButton(hit int32) bool {
	return hit == hitMinimize || hit == hitClose
}

func (s *nativeCaption) geometry() (captionGeometry, captionRect, bool) {
	var windowRect, client captionRect
	ok, _, _ := user32.NewProc("GetWindowRect").Call(s.hwnd, uintptr(unsafe.Pointer(&windowRect)))
	if ok == 0 {
		return captionGeometry{}, captionRect{}, false
	}
	ok, _, _ = user32.NewProc("GetClientRect").Call(s.hwnd, uintptr(unsafe.Pointer(&client)))
	if ok == 0 {
		return captionGeometry{}, captionRect{}, false
	}
	origin := captionPoint{}
	ok, _, _ = user32.NewProc("ClientToScreen").Call(s.hwnd, uintptr(unsafe.Pointer(&origin)))
	if ok == 0 {
		return captionGeometry{}, captionRect{}, false
	}
	client.right += origin.x - windowRect.left
	client.bottom += origin.y - windowRect.top
	client.left = origin.x - windowRect.left
	client.top = origin.y - windowRect.top
	return makeCaptionGeometry(client, windowDPI(s.hwnd)), windowRect, true
}

func (s *nativeCaption) hit(screen captionPoint) int32 {
	g, windowRect, ok := s.geometry()
	if !ok {
		return 0
	}
	return g.hit(captionPoint{screen.x - windowRect.left, screen.y - windowRect.top})
}

func (s *nativeCaption) clientMousePoint(value uintptr) captionPoint {
	point := screenMousePoint(value)
	_, _, _ = user32.NewProc("ClientToScreen").Call(s.hwnd, uintptr(unsafe.Pointer(&point)))
	return point
}

func (s *nativeCaption) updateHover(hit int32) {
	if !captionButton(hit) {
		hit = 0
	}
	if s.hover != hit {
		s.hover = hit
		s.paint()
	}
}

func (s *nativeCaption) command(hit int32) {
	if hit == hitClose {
		// WM_CLOSE goes through the existing close-to-tray subclass.
		user32.NewProc("PostMessageW").Call(s.hwnd, 0x0010, 0, 0)
	} else if hit == hitMinimize {
		user32.NewProc("ShowWindow").Call(s.hwnd, 6) // SW_MINIMIZE
	}
}

func (s *nativeCaption) menu() {
	geometry, rect, ok := s.geometry()
	if !ok {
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
	hasTray := trayStates[s.hwnd] != nil
	trayStatesMu.Unlock()
	if hasTray {
		items = append(items, menuItem{"Exit Raah VPN", trayExitSystemCommand})
	}
	appendMenu := user32.NewProc("AppendMenuW")
	for _, item := range items {
		label, _ := windows.UTF16PtrFromString(item.label)
		appendMenu.Call(menu, 0, item.command, uintptr(unsafe.Pointer(label)))
	}
	command, _, _ := user32.NewProc("TrackPopupMenu").Call(menu, 0x100|2,
		uintptr(rect.left+geometry.caption.left), uintptr(rect.top+geometry.caption.bottom), 0, s.hwnd, 0)
	if command != 0 {
		user32.NewProc("PostMessageW").Call(s.hwnd, 0x0112, command, 0)
	}
}

func captionColor(r, g, b byte) uintptr { return uintptr(r) | uintptr(g)<<8 | uintptr(b)<<16 }

func captionFill(dc uintptr, rect captionRect, color uintptr) {
	if rect.right <= rect.left || rect.bottom <= rect.top {
		return
	}
	brush, _, _ := captionGDI.NewProc("CreateSolidBrush").Call(color)
	if brush == 0 {
		return
	}
	_, _, _ = user32.NewProc("FillRect").Call(dc, uintptr(unsafe.Pointer(&rect)), brush)
	_, _, _ = captionGDI.NewProc("DeleteObject").Call(brush)
}

func (s *nativeCaption) paint() {
	minimized, _, _ := user32.NewProc("IsIconic").Call(s.hwnd)
	if minimized != 0 {
		return
	}
	g, windowRect, ok := s.geometry()
	if !ok {
		return
	}
	dc, _, _ := user32.NewProc("GetWindowDC").Call(s.hwnd)
	if dc == 0 {
		return
	}
	defer user32.NewProc("ReleaseDC").Call(s.hwnd, dc)
	width, height := windowRect.right-windowRect.left, windowRect.bottom-windowRect.top
	background := captionColor(0x10, 0x16, 0x1f)
	captionFill(dc, captionRect{0, 0, width, g.caption.bottom}, background)
	var client captionRect
	_, _, _ = user32.NewProc("GetClientRect").Call(s.hwnd, uintptr(unsafe.Pointer(&client)))
	clientBottom := g.caption.bottom + client.bottom
	captionFill(dc, captionRect{0, g.caption.bottom, g.caption.left, height}, background)
	captionFill(dc, captionRect{g.caption.right, g.caption.bottom, width, height}, background)
	captionFill(dc, captionRect{g.caption.left, clientBottom, g.caption.right, height}, background)
	separator := captionColor(0x26, 0x33, 0x42)
	captionFill(dc, captionRect{g.caption.left, g.caption.bottom - 1, g.caption.right, g.caption.bottom}, separator)
	dpi := windowDPI(s.hwnd)
	for _, button := range []struct {
		rect captionRect
		hit  int32
	}{{g.minimize, hitMinimize}, {g.close, hitClose}} {
		if s.hover == button.hit {
			color := captionColor(0x1c, 0x29, 0x36)
			if button.hit == hitClose {
				color = captionColor(0x5a, 0x26, 0x32)
			}
			captionFill(dc, button.rect, color)
		}
		s.drawButton(dc, button.rect, button.hit, dpi)
	}
	icon, _, _ := user32.NewProc("GetClassLongPtrW").Call(s.hwnd, ^uintptr(33)) // GCLP_HICONSM
	if icon == 0 {
		icon, _, _ = user32.NewProc("GetClassLongPtrW").Call(s.hwnd, ^uintptr(13))
	}
	if icon != 0 {
		_, _, _ = user32.NewProc("DrawIconEx").Call(dc, uintptr(g.icon.left), uintptr(g.icon.top), icon, uintptr(g.icon.right-g.icon.left), uintptr(g.icon.bottom-g.icon.top), 0, 0, 3)
	}
	face, _ := windows.UTF16PtrFromString("Segoe UI")
	font, _, _ := captionGDI.NewProc("CreateFontW").Call(uintptr(-physicalPixels(13, dpi)), 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 5, 0, uintptr(unsafe.Pointer(face)))
	if font != 0 {
		old, _, _ := captionGDI.NewProc("SelectObject").Call(dc, font)
		defer func() {
			_, _, _ = captionGDI.NewProc("SelectObject").Call(dc, old)
			_, _, _ = captionGDI.NewProc("DeleteObject").Call(font)
		}()
	}
	_, _, _ = captionGDI.NewProc("SetBkMode").Call(dc, 1)
	_, _, _ = captionGDI.NewProc("SetTextColor").Call(dc, captionColor(0xcf, 0xdb, 0xe6))
	label, _ := windows.UTF16PtrFromString("Raah VPN")
	_, _, _ = user32.NewProc("DrawTextW").Call(dc, uintptr(unsafe.Pointer(label)), uintptr(^uint32(0)), uintptr(unsafe.Pointer(&g.title)), 0x0020|0x0004|0x8000|0x0800)
}

func (s *nativeCaption) drawButton(dc uintptr, rect captionRect, hit int32, dpi uint32) {
	color := captionColor(0xb9, 0xc8, 0xd8)
	if s.hover == hit {
		color = captionColor(0x8a, 0xdb, 0xc2)
		if hit == hitClose {
			color = captionColor(0xff, 0xeb, 0xef)
		}
	}
	pen, _, _ := captionGDI.NewProc("CreatePen").Call(0, uintptr(physicalPixels(1, dpi)), color)
	if pen == 0 {
		return
	}
	old, _, _ := captionGDI.NewProc("SelectObject").Call(dc, pen)
	defer func() {
		_, _, _ = captionGDI.NewProc("SelectObject").Call(dc, old)
		_, _, _ = captionGDI.NewProc("DeleteObject").Call(pen)
	}()
	centerX, centerY := (rect.left+rect.right)/2, (rect.top+rect.bottom)/2
	half := physicalPixels(5, dpi)
	line := func(x1, y1, x2, y2 int32) {
		_, _, _ = captionGDI.NewProc("MoveToEx").Call(dc, uintptr(x1), uintptr(y1), 0)
		_, _, _ = captionGDI.NewProc("LineTo").Call(dc, uintptr(x2), uintptr(y2))
	}
	switch hit {
	case hitMinimize:
		line(centerX-half, centerY+physicalPixels(2, dpi), centerX+half, centerY+physicalPixels(2, dpi))
	case hitClose:
		line(centerX-half, centerY-half, centerX+half, centerY+half)
		line(centerX+half, centerY-half, centerX-half, centerY+half)
	}
}
