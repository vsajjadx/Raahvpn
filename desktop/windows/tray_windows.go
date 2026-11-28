//go:build windows

package main

import (
	"sync"
	"unsafe"

	"golang.org/x/sys/windows"
)

const (
	traySubclassID        = 0x52415452
	trayCallbackMessage   = 0x8000 + 41
	trayIconID            = 1
	trayExitSystemCommand = 0x1ff0
)

var (
	trayShell    = windows.NewLazySystemDLL("shell32.dll")
	trayControls = windows.NewLazySystemDLL("comctl32.dll")
	trayStatesMu sync.Mutex
	trayStates   = map[uintptr]*notificationArea{}
	trayCallback uintptr
)

func init() { trayCallback = windows.NewCallback(trayWindowProc) }

// NOTIFYICONDATAW; the compiler supplies native pointer alignment.
type trayIconData struct {
	Size                uint32
	Window              uintptr
	ID, Flags, Callback uint32
	Icon                uintptr
	Tip                 [128]uint16
	State, StateMask    uint32
	Info                [256]uint16
	Version             uint32
	InfoTitle           [64]uint16
	InfoFlags           uint32
	GUID                windows.GUID
	BalloonIcon         uintptr
}

type notificationArea struct {
	hwnd                 uintptr
	icon                 uintptr // Borrowed window-class icon; never destroy it here.
	taskbarCreated       uint32
	shellRecoveryAllowed bool
	lifecycle            trayLifecycle
	closed               bool
}

func installNotificationArea(hwnd uintptr) *notificationArea {
	setSubclass := trayControls.NewProc("SetWindowSubclass")
	if setSubclass.Find() != nil || trayControls.NewProc("DefSubclassProc").Find() != nil ||
		trayControls.NewProc("RemoveWindowSubclass").Find() != nil || trayShell.NewProc("Shell_NotifyIconW").Find() != nil {
		return nil
	}
	s := &notificationArea{hwnd: hwnd}
	s.icon, _, _ = user32.NewProc("SendMessageW").Call(hwnd, 0x007f, 2, 0) // WM_GETICON, ICON_SMALL2
	if s.icon == 0 {
		s.icon, _, _ = user32.NewProc("GetClassLongPtrW").Call(hwnd, ^uintptr(33))
	}
	if s.icon == 0 {
		s.icon, _, _ = user32.NewProc("LoadIconW").Call(0, 32512)
	} // Shared IDI_APPLICATION fallback.
	name, _ := windows.UTF16PtrFromString("TaskbarCreated")
	registered, _, _ := user32.NewProc("RegisterWindowMessageW").Call(uintptr(unsafe.Pointer(name)))
	s.taskbarCreated = uint32(registered)
	s.lifecycle.hide = func() { user32.NewProc("ShowWindow").Call(hwnd, 0) }
	s.lifecycle.minimize = func() { user32.NewProc("ShowWindow").Call(hwnd, 6) }
	s.lifecycle.show = func() {
		user32.NewProc("ShowWindow").Call(hwnd, 9) // SW_RESTORE preserves normal placement.
		user32.NewProc("SetForegroundWindow").Call(hwnd)
	}
	s.lifecycle.requestClose = func() { user32.NewProc("PostMessageW").Call(hwnd, 0x0010, 0, 0) }
	trayStatesMu.Lock()
	trayStates[hwnd] = s
	trayStatesMu.Unlock()
	ok, _, _ := setSubclass.Call(hwnd, trayCallback, traySubclassID, 0)
	if ok == 0 {
		trayStatesMu.Lock()
		delete(trayStates, hwnd)
		trayStatesMu.Unlock()
		return nil
	}
	// Keep an explicit exit accessible through Alt+Space / the taskbar system
	// menu even when Explorer cannot register a notification-area icon.
	systemMenu, _, _ := user32.NewProc("GetSystemMenu").Call(hwnd, 0)
	exitLabel, _ := windows.UTF16PtrFromString("Exit Raah VPN")
	if systemMenu != 0 && !customCaptionInstalled(hwnd) {
		user32.NewProc("AppendMenuW").Call(systemMenu, 0, trayExitSystemCommand, uintptr(unsafe.Pointer(exitLabel)))
	}
	// This app is elevated. Permit Explorer's recovery broadcast across UIPI.
	filter := user32.NewProc("ChangeWindowMessageFilterEx")
	if s.taskbarCreated != 0 && filter.Find() == nil {
		recoveryOK, _, _ := filter.Call(hwnd, uintptr(s.taskbarCreated), 1, 0)
		callbackOK, _, _ := filter.Call(hwnd, trayCallbackMessage, 1, 0)
		s.shellRecoveryAllowed = recoveryOK != 0 && callbackOK != 0
	}
	s.lifecycle.available = s.addIcon()
	return s
}

func (s *notificationArea) iconData() trayIconData {
	data := trayIconData{Window: s.hwnd, ID: trayIconID, Icon: s.icon, Flags: 1 | 2 | 4 | 0x80, Callback: trayCallbackMessage}
	data.Size = uint32(unsafe.Sizeof(data))
	label, _ := windows.UTF16FromString("Raah VPN — Open or Exit")
	copy(data.Tip[:], label)
	return data
}
func (s *notificationArea) addIcon() bool {
	if s.closed || s.lifecycle.exiting || s.icon == 0 || !s.shellRecoveryAllowed {
		return false
	}
	data := s.iconData()
	ok, _, _ := trayShell.NewProc("Shell_NotifyIconW").Call(0, uintptr(unsafe.Pointer(&data)))
	if ok == 0 {
		return false
	}
	data.Version = 4
	trayShell.NewProc("Shell_NotifyIconW").Call(4, uintptr(unsafe.Pointer(&data)))
	return true
}
func (s *notificationArea) Close() {
	if s == nil || s.closed {
		return
	}
	s.closed = true
	systemMenu, _, _ := user32.NewProc("GetSystemMenu").Call(s.hwnd, 0)
	if systemMenu != 0 {
		user32.NewProc("RemoveMenu").Call(systemMenu, trayExitSystemCommand, 0)
	}
	data := s.iconData()
	trayShell.NewProc("Shell_NotifyIconW").Call(2, uintptr(unsafe.Pointer(&data)))
	trayControls.NewProc("RemoveWindowSubclass").Call(s.hwnd, trayCallback, traySubclassID)
	trayStatesMu.Lock()
	delete(trayStates, s.hwnd)
	trayStatesMu.Unlock()
}
func (s *notificationArea) menu() {
	menu, _, _ := user32.NewProc("CreatePopupMenu").Call()
	if menu == 0 {
		s.lifecycle.restore()
		return
	}
	defer user32.NewProc("DestroyMenu").Call(menu)
	open, _ := windows.UTF16PtrFromString("Open Raah VPN")
	exit, _ := windows.UTF16PtrFromString("Exit")
	appendMenu := user32.NewProc("AppendMenuW")
	first, _, _ := appendMenu.Call(menu, 0, 1, uintptr(unsafe.Pointer(open)))
	appendMenu.Call(menu, 0x800, 0, 0)
	last, _, _ := appendMenu.Call(menu, 0, 2, uintptr(unsafe.Pointer(exit)))
	if first == 0 || last == 0 {
		s.lifecycle.restore()
		return
	}
	point := captionPoint{}
	user32.NewProc("GetCursorPos").Call(uintptr(unsafe.Pointer(&point)))
	user32.NewProc("SetForegroundWindow").Call(s.hwnd)
	selected, _, _ := user32.NewProc("TrackPopupMenu").Call(menu, 0x100|2, uintptr(point.x), uintptr(point.y), 0, s.hwnd, 0)
	// Required by the notification-area menu contract for outside-click dismissal.
	user32.NewProc("PostMessageW").Call(s.hwnd, 0, 0, 0)
	switch selected {
	case 1:
		s.lifecycle.restore()
	case 2:
		s.lifecycle.exit()
	}
}
func trayWindowProc(hwnd, msg, wParam, lParam, id, ref uintptr) uintptr {
	trayStatesMu.Lock()
	s := trayStates[hwnd]
	trayStatesMu.Unlock()
	if s != nil {
		switch {
		case msg == 0x0112 && wParam&0xfff0 == trayExitSystemCommand:
			s.lifecycle.exit()
			return 0
		case msg == 0x0010: // WM_CLOSE (caption X, Alt+F4 and system menu).
			if !s.lifecycle.exiting && !s.lifecycle.available {
				s.lifecycle.available = s.addIcon()
			}
			if s.lifecycle.closeRequested() {
				return 0
			}
		case msg == trayCallbackMessage:
			switch lParam & 0xffff {
			case 0x0202, 0x0203, 0x0400, 0x0401:
				s.lifecycle.restore() // click/double click/keyboard select
			case 0x0205, 0x007b:
				s.menu() // right click/context menu
			}
			return 0
		case s.taskbarCreated != 0 && msg == uintptr(s.taskbarCreated):
			s.lifecycle.shellRestarted(s.addIcon())
			return 0
		case msg == 0x0082: // WM_NCDESTROY, including OS shutdown and explicit Exit.
			s.Close()
		}
	}
	result, _, _ := trayControls.NewProc("DefSubclassProc").Call(hwnd, msg, wParam, lParam)
	return result
}
