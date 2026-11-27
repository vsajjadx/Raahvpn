package main

import "errors"

// Used only after acquiring the BFE write transaction. An implicit lifecycle
// refresh must never create protection after a separate recovery CLI removed it.
func implicitProtectionRefresh(blockCount int) (enabled, replace bool, err error) {
	if blockCount == 0 {
		return false, false, nil
	}
	if blockCount == 4 {
		return true, true, nil
	}
	return true, false, errors.New("incomplete persistent protection policy")
}

// Optional protection must not require BFE for ordinary tunnel transitions
// when no owned policy is known active. Any known partial policy is active,
// so its existing transactional refresh and fail-closed behavior are retained.
func optionalProtectionRefresh(enabled bool, refresh func() error) error {
	if !enabled {
		return nil
	}
	return refresh()
}

type PolicyRule struct {
	Name       string
	Weight     uint8
	Permit     bool
	Conditions int
}

// This exact plan is shared by the native installer guard, ownership cleanup,
// and portable tests. Every permit requires its specific scoped conditions.
func fullTunnelPolicy(hasTunnel bool) []PolicyRule {
	var rules []PolicyRule
	for _, direction := range []string{"out", "in"} {
		for _, family := range []string{"v4", "v6"} {
			suffix := "-" + direction + "-" + family
			rules = append(rules, PolicyRule{"loopback" + suffix, 15, true, 1}, PolicyRule{"engine" + suffix, 14, true, 1})
			if hasTunnel {
				rules = append(rules, PolicyRule{"tunnel" + suffix, 13, true, 1})
			}
			rules = append(rules, PolicyRule{"block" + suffix, 0, false, 0})
		}
	}
	rules = append(rules, PolicyRule{"dhcp-out-v4", 12, true, 5}, PolicyRule{"dhcp-in-v4", 12, true, 4}, PolicyRule{"dhcp-out-v6-link", 12, true, 5}, PolicyRule{"dhcp-out-v6-site", 12, true, 5}, PolicyRule{"dhcp-in-v6-link", 12, true, 5})
	rules = append(rules, PolicyRule{"ndp-out-133-router", 12, true, 4})
	for _, message := range []string{"134", "135", "136"} {
		for _, scope := range []string{"link", "multicast"} {
			rules = append(rules, PolicyRule{"ndp-out-" + message + "-" + scope, 12, true, 4})
		}
	}
	for _, message := range []string{"133", "134", "135", "136"} {
		rules = append(rules, PolicyRule{"ndp-in-" + message + "-link", 12, true, 4})
	}
	for _, message := range []string{"133", "135"} {
		rules = append(rules, PolicyRule{"ndp-in-" + message + "-unspecified", 12, true, 4})
	}
	return rules
}

func validateInstalledRule(label string, weight uint8, permit bool, conditionCount int) error {
	for _, rule := range fullTunnelPolicy(true) {
		if rule.Name == label {
			if rule.Weight == weight && rule.Permit == permit && rule.Conditions == conditionCount {
				return nil
			}
			return errors.New("invalid protection rule shape")
		}
	}
	return errors.New("unknown protection rule")
}
