package main

import (
	"encoding/json"
	"testing"
)

func TestParsePPTPConfig(t *testing.T) {
	const valid = `{"outbounds":[{"type":"pptp","server":"vpn.example","server_port":1723,"username":"VPN\\user","password":"a password "} ]}`
	for name, tc := range map[string]struct {
		raw   string
		apps  string
		pkgs  []string
		guard bool
		found bool
		valid bool
	}{
		"standard payload":        {raw: valid, apps: "all", found: true, valid: true},
		"normal sing-box payload": {raw: `{"outbounds":[{"type":"vless"}],"route":{}}`, apps: "all", valid: true},
		"nondefault port":         {raw: `{"outbounds":[{"type":"pptp","server":"vpn.example","server_port":443,"username":"x","password":"y"}]}`, apps: "all", found: true},
		"IPv6 address":            {raw: `{"outbounds":[{"type":"pptp","server":"::1","server_port":1723,"username":"x","password":"y"}]}`, apps: "all", found: true},
		"URL instead of hostname": {raw: `{"outbounds":[{"type":"pptp","server":"https://vpn.example","server_port":1723,"username":"x","password":"y"}]}`, apps: "all", found: true},
		"empty username":          {raw: `{"outbounds":[{"type":"pptp","server":"vpn.example","server_port":1723,"username":"","password":"y"}]}`, apps: "all", found: true},
		"NUL in credential":       {raw: `{"outbounds":[{"type":"pptp","server":"vpn.example","server_port":1723,"username":"x","password":"y\u0000z"}]}`, apps: "all", found: true},
		"unrecognised option":     {raw: `{"outbounds":[{"type":"pptp","server":"vpn.example","server_port":1723,"username":"x","password":"y","pre_shared_key":"z"}]}`, apps: "all", found: true},
		"extra route":             {raw: `{"outbounds":[{"type":"pptp","server":"vpn.example","server_port":1723,"username":"x","password":"y"}],"route":{}}`, apps: "all", found: true},
		"additional outbound":     {raw: `{"outbounds":[{"type":"direct"},{"type":"pptp","server":"vpn.example","server_port":1723,"username":"x","password":"y"}]}`, apps: "all", found: true},
		"app include mode":        {raw: valid, apps: "include", found: true},
		"app list":                {raw: valid, apps: "all", pkgs: []string{"test.exe"}, found: true},
		"persistent protection":   {raw: valid, apps: "all", guard: true, found: true},
	} {
		t.Run(name, func(t *testing.T) {
			var config map[string]any
			if err := json.Unmarshal([]byte(tc.raw), &config); err != nil {
				t.Fatal(err)
			}
			settings, found, err := parsePPTPConfig(config, tc.apps, tc.pkgs, tc.guard)
			if found != tc.found || (err == nil) != tc.valid {
				t.Fatalf("recognized PPTP: %v, accepted: %v", found, err == nil)
			}
			if found && err == nil && (settings.server != "vpn.example" || settings.username != "VPN\\user" || settings.password != "a password ") {
				t.Fatal("PPTP settings changed during validation")
			}
		})
	}
}
