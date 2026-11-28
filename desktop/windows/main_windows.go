//go:build windows

package main

import (
	"context"
	"embed"
	"io/fs"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sync/atomic"
	"syscall"
	"time"

	webview2 "github.com/jchv/go-webview2"
	"github.com/jchv/go-webview2/webviewloader"
)

//go:embed all:web
var webBundle embed.FS

func main() {
	runtime.LockOSThread()
	recovery := len(os.Args) == 2 && os.Args[1] == "--network-unlock"
	if !recovery {
		release, err := acquireSingleInstance()
		if err != nil {
			message("Raah VPN is already open, or another instance could not be started.", false)
			return
		}
		defer release()
	}
	executable, err := os.Executable()
	if err != nil {
		message("The application folder could not be located.", false)
		return
	}
	directory := filepath.Dir(executable)
	helper := filepath.Join(directory, "raah-runtime.exe")
	if _, err = os.Stat(helper); err != nil {
		message("raah-runtime.exe is missing. Extract the complete application folder before starting Raah VPN.", false)
		return
	}
	if recovery {
		// Recovery must work while the ordinary helper owns its global mutex.
		// The dedicated CLI does not start an engine or a second RPC server.
		ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
		defer cancel()
		command := exec.CommandContext(ctx, helper, "protection", "off")
		command.Dir = directory
		command.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
		if command.Run() != nil {
			message("Network protection could not be disabled. Run Raah VPN as administrator and try again.", false)
		} else {
			message("Raah VPN network protection has been disabled.", false)
		}
		return
	}
	command := exec.Command(helper, "serve")
	command.Dir = directory
	command.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	backend, err := startProcessBackend(command, attachChildJob)
	if err != nil {
		message("The VPN runtime could not be started. Check the application files and administrator access.", false)
		return
	}
	defer backend.Close()
	startupContext, startupCancel := context.WithTimeout(context.Background(), 5*time.Second)
	_, startupFailure := backend.Call(startupContext, "status", nil)
	startupCancel()
	if startupFailure != nil {
		message("The VPN runtime did not respond. Close other Raah VPN windows and try again as administrator.", false)
		return
	}
	if version, err := webviewloader.GetInstalledVersion(); err != nil || version == "" {
		if message("Microsoft Edge WebView2 Runtime is required to display Raah VPN. Open Microsoft's official download page?", true) {
			openWebViewInstallerPage()
		}
		return
	}
	assets, err := fs.Sub(webBundle, "web")
	if err != nil {
		message("The application interface files could not be loaded.", false)
		return
	}
	listener, err := loopbackListener()
	if err != nil {
		message("The local application interface could not be started.", false)
		return
	}
	defer listener.Close()
	var ownerWindow atomic.Uintptr
	host, err := newDesktopHost(backend, assets, listener.Addr().String(), func() (*string, error) {
		return pickExecutable(ownerWindow.Load())
	})
	if err != nil {
		message("The application interface could not be prepared.", false)
		return
	}
	host.pickQR = func() (*string, error) { return pickQRImage(ownerWindow.Load()) }
	host.openTimeZoneSettings = openTimeZoneSettings
	host.openIpMapAttribution = openIpMapAttribution
	host.windowControl = func(action string) bool {
		return postWindowControl(ownerWindow.Load(), action)
	}
	host.pickImportFile = func(backupOnly bool) (*string, error) {
		return pickProfileFile(ownerWindow.Load(), backupOnly)
	}
	host.pickShareDestination = func(name string) (*string, error) {
		return pickShareDestination(ownerWindow.Load(), name)
	}
	server := &http.Server{Handler: host, ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 10 * time.Second, WriteTimeout: 95 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16 << 10}
	go func() { _ = server.Serve(listener) }()
	defer server.Close()
	dataDirectory, err := os.UserCacheDir()
	if err != nil {
		message("The private application data folder could not be located.", false)
		return
	}
	dataDirectory = filepath.Join(dataDirectory, "Raah", "WebView2")
	if err = os.MkdirAll(dataDirectory, 0700); err != nil {
		message("The private application data folder could not be created.", false)
		return
	}
	window := newRaahWindow(dataDirectory)
	if window == nil {
		message("The WebView2 interface could not be opened. Check your Microsoft WebView2 Runtime installation.", false)
		return
	}
	hwnd := uintptr(window.Window())
	defer window.Destroy()
	tray := installNotificationArea(hwnd)
	defer tray.Close()
	ownerWindow.Store(hwnd)
	window.Navigate(host.URL())
	window.Run()
}

func newRaahWindow(dataDirectory string) webview2.WebView {
	// Apply the WebView2 color before its first surface is created.
	os.Setenv("WEBVIEW2_DEFAULT_BACKGROUND_COLOR", "FF10161F")
	return webview2.NewWithOptions(webview2.WebViewOptions{
		Debug: false, AutoFocus: true, DataPath: dataDirectory,
		WindowOptions: webview2.WindowOptions{
			Title: "Raah VPN", Width: compactClientWidth, Height: compactClientHeight,
			IconId: 1, Center: true, Borderless: true, BeforeShow: configureCompactWindow,
		},
	})
}
