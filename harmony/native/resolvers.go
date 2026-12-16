package main

import (
	"net/netip"
	"strings"
)

func physicalResolvers(raw string) string {
	seen := make(map[netip.Addr]bool)
	var endpoints []string
	for _, value := range strings.Split(raw, ",") {
		addr, err := netip.ParseAddr(value)
		if err != nil {
			continue
		}
		addr = addr.Unmap()
		if !addr.IsGlobalUnicast() || addr.Zone() != "" || seen[addr] {
			continue
		}
		switch addr.String() {
		case "198.18.0.1", "198.18.0.2", "fdfe:dcba:9876::1", "fdfe:dcba:9876::2":
			continue
		}
		seen[addr] = true
		endpoints = append(endpoints, netip.AddrPortFrom(addr, 53).String())
	}
	return strings.Join(endpoints, ",")
}
