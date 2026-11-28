package main

import (
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func TestProfileFilePickerAndBackupSave(t *testing.T) {
	h := testHost(t, &fakeBackend{})
	path := filepath.Join(t.TempDir(), "transfer.zip")
	const zipBytes = "PK\x03\x04test"
	const encoded = "UEsDBHRlc3Q="
	h.pickShareDestination = func(name string) (*string, error) {
		if name != backupFileName {
			t.Fatalf("unexpected name: %q", name)
		}
		return &path, nil
	}
	h.pickImportFile = func(backupOnly bool) (*string, error) {
		if !backupOnly {
			t.Fatal("expected ZIP filter")
		}
		return &path, nil
	}
	call := func(body string) envelope {
		t.Helper()
		w := httptest.NewRecorder()
		h.ServeHTTP(w, bridgeRequest(h, body))
		var value envelope
		if err := json.Unmarshal(w.Body.Bytes(), &value); err != nil {
			t.Fatal(err)
		}
		return value
	}
	if result := call(`{"method":"saveProfileBackup","args":{"base64":"` + encoded + `","path":"C:\\other.zip"}}`); result.Error == nil {
		t.Fatal("caller-supplied path was accepted")
	}
	if result := call(`{"method":"saveProfileBackup","args":{"base64":"` + encoded + `"}}`); result.Error != nil || result.Result != true {
		t.Fatalf("save failed: %+v", result.Error)
	}
	if data, err := os.ReadFile(path); err != nil || string(data) != zipBytes {
		t.Fatalf("backup data changed: %v", err)
	}
	result := call(`{"method":"pickProfileFile","args":{"backupOnly":true}}`)
	file, ok := result.Result.(map[string]any)
	if result.Error != nil || !ok || file["name"] != "transfer.zip" || file["base64"] != encoded {
		t.Fatalf("file picker returned an invalid result: %+v", result.Error)
	}
}
