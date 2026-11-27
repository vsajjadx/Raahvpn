package main

import (
	"reflect"
	"testing"
)

func trayFixture(available bool) (*trayLifecycle, *[]string) {
	calls := []string{}
	record := func(name string) func() { return func() { calls = append(calls, name) } }
	return &trayLifecycle{available: available, hide: record("hide"), minimize: record("minimize"), show: record("show"), requestClose: record("close")}, &calls
}
func TestCloseKeepsWindowAndRuntimeAlive(t *testing.T) {
	for _, available := range []bool{false, true} {
		state, calls := trayFixture(available)
		if !state.closeRequested() {
			t.Fatal("ordinary close reached WebView destruction")
		}
		want := "minimize"
		if available {
			want = "hide"
		}
		if !reflect.DeepEqual(*calls, []string{want}) || state.exiting || state.hidden != available {
			t.Fatalf("unsafe close state: %+v calls=%v", state, *calls)
		}
	}
}
func TestTrayRestoreAndExplicitExit(t *testing.T) {
	state, calls := trayFixture(true)
	state.closeRequested()
	state.restore()
	state.exit()
	if state.hidden || !state.exiting || !reflect.DeepEqual(*calls, []string{"hide", "show", "close"}) {
		t.Fatalf("wrong lifecycle: %+v %v", state, *calls)
	}
	if state.closeRequested() {
		t.Fatal("explicit Exit must reach ordinary graceful cleanup")
	}
	state.restore()
	state.exit()
	if len(*calls) != 3 {
		t.Fatal("exit must be idempotent and cannot restore window")
	}
}
func TestExplorerRestartCannotStrandHiddenWindow(t *testing.T) {
	for _, restored := range []bool{false, true} {
		state, calls := trayFixture(true)
		state.closeRequested()
		state.shellRestarted(restored)
		if state.available != restored || state.hidden != restored {
			t.Fatalf("wrong shell recovery: %+v", state)
		}
		if restored && !reflect.DeepEqual(*calls, []string{"hide"}) {
			t.Fatal(*calls)
		}
		if !restored && !reflect.DeepEqual(*calls, []string{"hide", "show"}) {
			t.Fatal(*calls)
		}
	}
}
