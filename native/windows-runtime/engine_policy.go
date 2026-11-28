package main

func unsafeEngineConfig(value any) bool {
	switch v := value.(type) {
	case map[string]any:
		if t, _ := v["type"].(string); t == "tor" {
			for key := range v {
				if key != "type" && key != "tag" {
					return true
				}
			}
		}
		for key, child := range v {
			if key == "executable_path" || key == "plugin_opts" || key == "up" || key == "down" || key == "wrapper_path" {
				return true
			}
			if unsafeEngineConfig(child) {
				return true
			}
		}
	case []any:
		for _, child := range v {
			if unsafeEngineConfig(child) {
				return true
			}
		}
	}
	return false
}

func directRouting(config map[string]any) bool {
	nodes := map[string]map[string]any{}
	firstOutbound := ""
	for _, list := range []string{"outbounds", "endpoints"} {
		values, _ := config[list].([]any)
		for _, value := range values {
			if node, ok := value.(map[string]any); ok {
				if tag, ok := node["tag"].(string); ok {
					if firstOutbound == "" {
						firstOutbound = tag
					}
					nodes[tag] = node
				}
			}
		}
	}
	var direct func(string, map[string]bool) bool
	direct = func(tag string, seen map[string]bool) bool {
		if seen[tag] {
			return false
		}
		seen[tag] = true
		node := nodes[tag]
		if node["type"] == "direct" {
			return true
		}
		if node["type"] == "selector" || node["type"] == "urltest" {
			if target, ok := node["default"].(string); ok && direct(target, seen) {
				return true
			}
			if values, ok := node["outbounds"].([]any); ok {
				for _, value := range values {
					if target, ok := value.(string); ok && direct(target, seen) {
						return true
					}
				}
			}
		}
		return false
	}
	targetsDirect := func(tag string) bool { return direct(tag, map[string]bool{}) }
	route, _ := config["route"].(map[string]any)
	target, _ := route["final"].(string)
	if target == "" {
		target = firstOutbound
	}
	if targetsDirect(target) {
		return true
	}
	const serverDNS = "raah-server-dns"
	const bootstrapDNS = "raah-bootstrap"
	var scans func(any, bool) bool
	scans = func(value any, applicationDNS bool) bool {
		switch v := value.(type) {
		case map[string]any:
			if v["server"] == serverDNS || (applicationDNS && v["server"] == bootstrapDNS) {
				return true
			}
			if target, ok := v["outbound"].(string); ok && targetsDirect(target) {
				return true
			}
			for _, child := range v {
				if scans(child, applicationDNS) {
					return true
				}
			}
		case []any:
			for _, child := range v {
				if scans(child, applicationDNS) {
					return true
				}
			}
		}
		return false
	}
	if route["default_domain_resolver"] == serverDNS || scans(route["default_domain_resolver"], false) || scans(route["rules"], true) {
		return true
	}
	dns, _ := config["dns"].(map[string]any)
	finalDNS, _ := dns["final"].(string)
	if finalDNS == serverDNS || finalDNS == bootstrapDNS || scans(dns["rules"], true) {
		return true
	}
	if values, ok := dns["servers"].([]any); ok {
		for index, value := range values {
			server, ok := value.(map[string]any)
			if !ok {
				continue
			}
			if server["tag"] == bootstrapDNS && index == 0 && finalDNS == "" {
				return true
			}
			kind, _ := server["type"].(string)
			if server["tag"] == serverDNS {
				// This resolver is for dialing an outbound, never for application DNS.
				if kind != "local" || len(server) != 2 || (index == 0 && finalDNS == "") {
					return true
				}
				continue
			}
			if kind == "hosts" || kind == "fakeip" {
				continue
			}
			target, _ := server["detour"].(string)
			if target == "" || targetsDirect(target) {
				tls, _ := server["tls"].(map[string]any)
				port, _ := server["server_port"].(float64)
				legacyBootstrap := kind == "tls" && port == 853
				httpsBootstrap := kind == "https" && port == 443 && server["path"] == "/dns-query" && tls["enabled"] == true && tls["insecure"] != true
				if server["tag"] != bootstrapDNS || server["server"] != "1.1.1.1" ||
					tls["server_name"] != "cloudflare-dns.com" || (!legacyBootstrap && !httpsBootstrap) {
					return true
				}
			}
		}
	}
	return false
}

func managedTun(config map[string]any) bool {
	return managedTunInbound(config) != nil
}

func managedTunInbound(config map[string]any) map[string]any {
	values, _ := config["inbounds"].([]any)
	var inbound map[string]any
	for _, value := range values {
		node, ok := value.(map[string]any)
		if !ok || node["type"] != "tun" {
			continue
		}
		if inbound != nil || node["tag"] != "raah-tun" || node["interface_name"] != "Raah" || node["auto_route"] != true {
			return nil
		}
		addresses, _ := node["address"].([]any)
		v4, v6 := false, false
		for _, address := range addresses {
			if address == "172.28.0.1/30" {
				v4 = true
			}
			if address == "fdfe:dcba:9876::1/126" {
				v6 = true
			}
		}
		if !v4 || !v6 {
			return nil
		}
		inbound = node
	}
	return inbound
}
