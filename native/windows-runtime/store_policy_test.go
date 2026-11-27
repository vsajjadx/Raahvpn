package main

import "testing"

func TestVaultKeysAreExactApplicationKeys(t *testing.T) {
	for _, key := range []string{"raah.vault.v2", "raah.profiles.v1", "raah.setting.raah.settings.v1", "raah.setting.raah.selected.v1"} {
		if !allowedSecretKey(key) {
			t.Fatalf("required app key denied: %s", key)
		}
	}
	for _, key := range []string{"", "../config", "raah.setting.other", "raah.vault.v2.extra", "unrelated.secret"} {
		if allowedSecretKey(key) {
			t.Fatalf("foreign key accepted: %s", key)
		}
	}
}
