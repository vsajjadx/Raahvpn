package main

import (
	"errors"
	"strings"
	"testing"
)

func TestExternalRecoveryCannotBeRearmedByImplicitRefresh(t *testing.T) {
	enabled, replace, err := implicitProtectionRefresh(0)
	if enabled || replace || err != nil {
		t.Fatal("removed policy must remain absent")
	}
	enabled, replace, err = implicitProtectionRefresh(4)
	if !enabled || !replace || err != nil {
		t.Fatal("complete existing policy should refresh")
	}
}

func TestPartialProtectionRefreshFailsClosed(t *testing.T) {
	for _, count := range []int{1, 2, 3} {
		enabled, replace, err := implicitProtectionRefresh(count)
		if !enabled || replace || err == nil {
			t.Fatal("partial policy must fail closed without replacement")
		}
	}
}

func TestPolicyKeepsBothDirectionsBlockedWhenTunnelAbsent(t *testing.T) {
	rules := fullTunnelPolicy(false)
	blocked := map[string]bool{}
	for _, rule := range rules {
		if strings.HasPrefix(rule.Name, "tunnel-") {
			t.Fatal("absent tunnel permitted")
		}
		if !rule.Permit {
			if rule.Weight != 0 || rule.Conditions != 0 {
				t.Fatal("invalid default deny")
			}
			blocked[rule.Name] = true
		}
	}
	for _, name := range []string{"block-out-v4", "block-out-v6", "block-in-v4", "block-in-v6"} {
		if !blocked[name] {
			t.Fatalf("missing protected layer %s", name)
		}
	}
	if len(blocked) != 4 {
		t.Fatal("unexpected deny scope")
	}
}
func TestPolicyPermitsAreScopedAndHigherPriority(t *testing.T) {
	seen := map[string]bool{}
	for _, rule := range fullTunnelPolicy(true) {
		if seen[rule.Name] {
			t.Fatalf("duplicate owned key %s", rule.Name)
		}
		seen[rule.Name] = true
		if rule.Permit && (rule.Conditions == 0 || rule.Weight == 0) {
			t.Fatalf("unscoped permit %+v", rule)
		}
		if err := validateInstalledRule(rule.Name, rule.Weight, rule.Permit, rule.Conditions); err != nil {
			t.Fatal(err)
		}
	}
}
func TestInstallerRejectsUnscopedOrUnknownPermit(t *testing.T) {
	for _, label := range []string{"engine-out-v4", "loopback-in-v6", "tunnel-out-v4", "unknown"} {
		if validateInstalledRule(label, 14, true, 0) == nil {
			t.Fatalf("unscoped permit accepted: %s", label)
		}
	}
	if validateInstalledRule("block-out-v4", 0, false, 0) != nil {
		t.Fatal("default deny rejected")
	}
	if validateInstalledRule("engine-in-v6", 14, true, 1) != nil {
		t.Fatal("scoped engine permit rejected")
	}
	if validateInstalledRule("tunnel-out-v4", 0, true, 1) == nil {
		t.Fatal("wrong priority accepted")
	}
}
func TestDHCPAndNDPRequireBoundedDestinationAndServiceConditions(t *testing.T) {
	for _, rule := range fullTunnelPolicy(true) {
		if strings.HasPrefix(rule.Name, "dhcp-out-") && rule.Conditions != 5 {
			t.Fatal("outbound DHCP must constrain protocol, ports, service app and destination")
		}
		if strings.HasPrefix(rule.Name, "ndp-") && rule.Conditions != 4 {
			t.Fatal("NDP must constrain protocol, type, code and address scope")
		}
	}
}

func TestDisabledProtectionDoesNotRequireBFEForTunnelTransition(t *testing.T) {
	unavailable := errors.New("BFE unavailable")
	calls := 0
	err := optionalProtectionRefresh(false, func() error { calls++; return unavailable })
	if err != nil || calls != 0 {
		t.Fatalf("disabled protection must not open BFE or reject tunnel: calls=%d err=%v", calls, err)
	}
}

func TestActiveProtectionStillRequiresSuccessfulRefresh(t *testing.T) {
	unavailable := errors.New("BFE unavailable")
	calls := 0
	err := optionalProtectionRefresh(true, func() error { calls++; return unavailable })
	if !errors.Is(err, unavailable) || calls != 1 {
		t.Fatalf("active policy must retain failure: calls=%d err=%v", calls, err)
	}
}

func TestActiveProtectionRefreshRespectsRecoveryRemoval(t *testing.T) {
	replaced := false
	err := optionalProtectionRefresh(true, func() error {
		// Recovery has removed the rules before the refresh transaction acquired BFE.
		active, replace, err := implicitProtectionRefresh(0)
		if active {
			t.Fatal("recovery removal was ignored")
		}
		replaced = replace
		return err
	})
	if err != nil || replaced {
		t.Fatalf("implicit refresh reinstalled removed policy: replaced=%v err=%v", replaced, err)
	}
}
