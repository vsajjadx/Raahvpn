package main

func allowedSecretKey(key string) bool {
	switch key {
	case "raah.vault.v2", "raah.profiles.v1", "raah.setting.raah.settings.v1", "raah.setting.raah.selected.v1":
		return true
	default:
		return false
	}
}
