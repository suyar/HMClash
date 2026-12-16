package tunnel

import (
	"runtime"
	"testing"

	"github.com/metacubex/mihomo/component/process"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/rules/common"
)

type ownerProxy struct{ C.Proxy }

func (ownerProxy) Type() C.AdapterType              { return C.Direct }
func (ownerProxy) SupportUDP() bool                 { return true }
func (ownerProxy) Unwrap(*C.Metadata, bool) C.Proxy { return nil }

func TestHarmonyOwner(t *testing.T) {
	oldRules, oldProxies, oldMode := rules, proxies, mode
	oldResolver, oldFind := process.DefaultPackageNameResolver, FindProcessMode()
	t.Cleanup(func() {
		rules, proxies, mode = oldRules, oldProxies, oldMode
		process.DefaultPackageNameResolver = oldResolver
		SetFindProcessMode(oldFind)
	})
	const bundle = "com.example.browser"
	target, err := common.NewProcess(bundle, "selected", C.ProcessName)
	if err != nil {
		t.Fatal(err)
	}
	rules, proxies, mode = []C.Rule{target}, map[string]C.Proxy{"selected": ownerProxy{}}, Rule
	for _, tc := range []struct {
		name      string
		find      process.FindProcessMode
		owner     string
		wantMatch bool
		wantCalls int
	}{
		{"strict", process.FindProcessStrict, bundle, true, 1},
		{"always", process.FindProcessAlways, bundle, true, 1},
		{"restricted", process.FindProcessStrict, "", false, 1},
		{"other", process.FindProcessStrict, "com.example.other", false, 1},
		{"disabled", process.FindProcessOff, bundle, false, 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			SetFindProcessMode(tc.find)
			calls := 0
			process.DefaultPackageNameResolver = func(m *C.Metadata) (string, error) {
				calls++
				m.Uid = 12345
				return tc.owner, nil
			}
			m := &C.Metadata{Type: C.TUN, NetWork: C.TCP, Host: "example.invalid"}
			_, matched, err := resolveMetadata(m)
			if err != nil || (matched == target) != tc.wantMatch || calls != tc.wantCalls {
				t.Fatalf("matched=%v calls=%d err=%v", matched, calls, err)
			}
			if tc.wantCalls > 0 && (m.Uid != 12345 || m.Process != tc.owner) {
				t.Fatalf("uid=%d process=%q", m.Uid, m.Process)
			}
		})
	}
	t.Run("uid-only", func(t *testing.T) {
		if runtime.GOOS != "linux" && runtime.GOOS != "android" {
			t.Skip("UID rules require a Linux or Android target")
		}
		uidRule, err := common.NewUid("12345", "selected")
		if err != nil {
			t.Fatal(err)
		}
		rules = []C.Rule{target, uidRule}
		SetFindProcessMode(process.FindProcessStrict)
		process.DefaultPackageNameResolver = func(m *C.Metadata) (string, error) {
			m.Uid = 12345
			return "", nil
		}
		m := &C.Metadata{Type: C.TUN, NetWork: C.UDP, Host: "example.invalid"}
		_, matched, err := resolveMetadata(m)
		if err != nil || matched != uidRule || m.Process != "" {
			t.Fatal("unresolved packages must still allow UID matching")
		}
	})
}
