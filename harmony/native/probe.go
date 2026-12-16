package main

import (
	"encoding/json"
	"strings"
)

func probeRoutes(raw []byte) []int {
	var batch []struct{ Text string }
	if json.Unmarshal(raw, &batch) != nil {
		return nil
	}
	var routes []int
	for _, entry := range batch {
		_, route, ok := strings.Cut(entry.Text, " --> developer.huawei.com:443 match ")
		if !ok || !strings.HasPrefix(entry.Text, "[TCP] ") {
			continue
		}
		_, chain, ok := strings.Cut(route, " using ")
		if !ok {
			continue
		}
		switch chain {
		case "HM-Offline[DIRECT]", "DIRECT":
			routes = append(routes, 1)
		case "HM-Offline[REJECT]", "REJECT":
			routes = append(routes, 0)
		}
	}
	return routes
}
