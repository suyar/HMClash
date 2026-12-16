package main

import "testing"

func TestProbeRoutes(t *testing.T) {
	batch := []byte(`[
 {"text":"[TCP] local --> developer.huawei.com:443 match Domain(developer.huawei.com) using HM-Offline[DIRECT]"},
 {"text":"[TCP] local --> other.test:443 match Domain(other.test) using REJECT"},
 {"text":"[TCP] local --> developer.huawei.com:443 match Domain(developer.huawei.com) using HM-Offline[REJECT]"}
 ]`)
	if got := probeRoutes(batch); len(got) != 2 || got[0] != 1 || got[1] != 0 {
		t.Fatal(got)
	}
}
