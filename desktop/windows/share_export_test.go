package main

import (
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func TestSaveSharedEntryUsesOnlyThePickedDestination(t *testing.T) {
	h := testHost(t, &fakeBackend{})
	const contents = `{"raah_share":1,"name":"آزمایش","subscription":"https://provider.example/?token=%2B"}`
	target := filepath.Join(t.TempDir(), "selected.json")
	pickerCalls := 0
	h.pickShareDestination = func(name string) (*string, error) {
		pickerCalls++
		if name != "raah-subscription.json" {
			t.Fatalf("unexpected suggested name: %q", name)
		}
		return &target, nil
	}
	request := func(args map[string]string) envelope {
		t.Helper()
		raw, err := json.Marshal(args)
		if err != nil {
			t.Fatal(err)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, bridgeRequest(h, `{"method":"saveSharedEntry","args":`+string(raw)+`}`))
		var result envelope
		if err := json.Unmarshal(w.Body.Bytes(), &result); err != nil {
			t.Fatalf("invalid response: %v", err)
		}
		return result
	}
	result := request(map[string]string{"fileName": "raah-subscription.json", "contents": contents, "path": target})
	if result.Error == nil || result.Error.Code != "INVALID_INPUT" || pickerCalls != 0 {
		t.Fatal("page-supplied paths must be rejected before opening the picker")
	}
	result = request(map[string]string{"fileName": "raah-subscription.json", "contents": contents})
	if result.Error != nil || result.Result != true || pickerCalls != 1 {
		t.Fatal("save did not report success")
	}
	saved, err := os.ReadFile(target)
	if err != nil || string(saved) != contents {
		t.Fatalf("file did not preserve the export: %v", err)
	}
	h.pickShareDestination = func(string) (*string, error) { return nil, nil }
	result = request(map[string]string{"fileName": "raah-subscription.json", "contents": contents})
	if result.Error != nil || result.Result != false {
		t.Fatal("cancel should report that no file was saved")
	}
}
