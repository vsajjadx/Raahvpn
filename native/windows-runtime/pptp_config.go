package main

import (
	"errors"
	"net/netip"
	"strings"
	"unicode/utf16"
)

type pptpSettings struct {
	server   string
	username string
	password string
}

func parsePPTPConfig(config map[string]any, appsMode string, packages []string, protected bool) (pptpSettings, bool, error) {
	var settings pptpSettings
	outbounds, _ := config["outbounds"].([]any)
	var pptp map[string]any
	for _, item := range outbounds {
		outbound, _ := item.(map[string]any)
		if outbound["type"] == "pptp" {
			pptp = outbound
			break
		}
	}
	if pptp == nil {
		return settings, false, nil
	}
	if appsMode != "all" || len(packages) != 0 {
		return settings, true, errors.New("PPTP requires All apps with no app exceptions.")
	}
	if protected {
		return settings, true, errors.New("Turn off persistent network protection before connecting to PPTP.")
	}
	if len(config) != 1 || len(outbounds) != 1 || len(pptp) != 5 {
		return settings, true, errors.New("PPTP requires a standalone connection using the default routing settings.")
	}
	if port, ok := pptp["server_port"].(float64); !ok || port != 1723 {
		return settings, true, errors.New("Windows PPTP requires TCP port 1723.")
	}
	settings.server, _ = pptp["server"].(string)
	settings.username, _ = pptp["username"].(string)
	settings.password, _ = pptp["password"].(string)
	if !validPPTPServer(settings.server) {
		return pptpSettings{}, true, errors.New("Enter an IPv4 address or hostname for the PPTP server.")
	}
	domain, username := pptpAccount(settings.username)
	if !validRASCredential(username, 256) || (domain != "" && !validRASCredential(domain, 15)) || !validRASCredential(settings.password, 256) {
		return pptpSettings{}, true, errors.New("Enter a valid PPTP username and password.")
	}
	return settings, true, nil
}

func pptpAccount(account string) (domain, username string) {
	domain, username, found := strings.Cut(account, "\\")
	if !found {
		return "", account
	}
	if domain == "" || strings.ContainsRune(username, '\\') {
		return "", ""
	}
	return domain, username
}

func validRASCredential(value string, maxLength int) bool {
	return strings.TrimSpace(value) != "" && !strings.ContainsRune(value, 0) && len(utf16.Encode([]rune(value))) <= maxLength
}

func validPPTPServer(server string) bool {
	if addr, err := netip.ParseAddr(server); err == nil {
		return validPPTPAddress(addr)
	}
	host := strings.TrimSuffix(server, ".")
	if host == "" || len(host) > 253 {
		return false
	}
	for label := range strings.SplitSeq(host, ".") {
		if len(label) == 0 || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return false
		}
		for _, character := range label {
			if !((character >= 'a' && character <= 'z') || (character >= 'A' && character <= 'Z') || (character >= '0' && character <= '9') || character == '-') {
				return false
			}
		}
	}
	return true
}

func validPPTPAddress(addr netip.Addr) bool {
	return addr.Is4() && addr.IsGlobalUnicast()
}
