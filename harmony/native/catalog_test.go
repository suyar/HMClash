package main

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestCatalog(t *testing.T) {
	home := t.TempDir()
	file := filepath.Join(home, "hm-apps-v1.json")
	now := time.Now().Unix()
	for _, tc := range []struct {
		name string
		data string
		want string
		ok   bool
	}{
		{"none", "", "", true},
		{"one", fmt.Sprintf(`[{"uid":42,"bundle":"com.example.a","checkedAt":%d}]`, now), "com.example.a", true},
		{"legacy", `[{"uid":42,"bundle":"com.example.a"}]`, "", true},
		{"expired", fmt.Sprintf(`[{"uid":42,"bundle":"com.example.a","checkedAt":%d}]`, now-604800), "", true},
		{"future", fmt.Sprintf(`[{"uid":42,"bundle":"com.example.a","checkedAt":%d}]`, now+600), "", true},
		{"shared", fmt.Sprintf(`[{"uid":42,"bundle":"com.example.a","checkedAt":%[1]d},{"uid":42,"bundle":"com.example.b","checkedAt":%[1]d},{"uid":42,"bundle":"com.example.a","checkedAt":%[1]d}]`, now), "", true},
		{"invalid", `[{"uid":42,"bundle":"../a"}]`, "", false},
		{"partial", `[{"uid":42,"bundle":"com.example.a"},`, "", false},
		{"root", `[{"uid":0,"bundle":"com.example.a"}]`, "", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if tc.data != "" {
				if err := os.WriteFile(file, []byte(tc.data), 0600); err != nil {
					t.Fatal(err)
				}
			}
			apps, ok := readCatalog(home)
			if ok != tc.ok || apps.resolve(42, "") != tc.want || apps.resolve(43, "") != "" ||
				apps.resolve(42, "com.system.test") != "com.system.test" {
				t.Fatal("incorrect process fallback")
			}
		})
	}
}
