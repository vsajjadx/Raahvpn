package main

// Notification-area actions never own the VPN runtime or the WebView lifetime.
// Explicit Exit forwards the ordinary window-close path and its existing cleanup.
type trayLifecycle struct {
	available, hidden, exiting         bool
	hide, minimize, show, requestClose func()
}

func (s *trayLifecycle) closeRequested() bool {
	if s.exiting {
		return false
	}
	if s.available {
		s.hide()
		s.hidden = true
	} else {
		s.minimize()
		s.hidden = false
	}
	return true
}
func (s *trayLifecycle) restore() {
	if s.exiting {
		return
	}
	s.show()
	s.hidden = false
}
func (s *trayLifecycle) shellRestarted(available bool) {
	s.available = available
	if s.hidden && !available {
		s.restore()
	}
}
func (s *trayLifecycle) exit() {
	if s.exiting {
		return
	}
	s.exiting = true
	s.requestClose()
}
