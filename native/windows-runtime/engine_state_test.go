package main

import "testing"

func TestReadinessCannotResurrectExitedProcess(t *testing.T) {
	done := make(chan struct{})
	if !connectionReady("connecting", true, done) {
		t.Fatal("live startup rejected")
	}
	close(done)
	if connectionReady("connecting", true, done) {
		t.Fatal("readiness resurrected exited process")
	}
	fresh := make(chan struct{})
	for _, state := range []string{"error", "disconnected", "disconnecting", "connected"} {
		if connectionReady(state, true, fresh) {
			t.Fatalf("overwrote %s", state)
		}
	}
	if connectionReady("connecting", false, fresh) || connectionReady("connecting", true, nil) {
		t.Fatal("no owned live process")
	}
}
