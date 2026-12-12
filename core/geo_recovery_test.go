package core

import (
	"bytes"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/metacubex/mihomo/component/geodata"
	"github.com/metacubex/mihomo/component/geodata/router"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"google.golang.org/protobuf/proto"
)

func TestHarmonyGeoPartialSources(t *testing.T) {
	raw, err := unmarshalHarmonyProfile([]byte("geox-url:\n  geosite: https://example.test/site\n"))
	if err != nil || raw.GeoXUrl != (config.RawGeoXUrl{GeoSite: "https://example.test/site"}) {
		t.Fatalf("partial subscription: %+v %v", raw, err)
	}
	raw, err = unmarshalHarmonyProfile([]byte("rules: []\n"))
	if err != nil || raw.GeoXUrl != (config.RawGeoXUrl{}) {
		t.Fatal("implicit defaults became subscription URLs")
	}
}

func TestHarmonyGeoMissing(t *testing.T) {
	for message, expected := range map[string]string{
		"rules[14] [GEOSITE,github-copilot,DIRECT] error: load GeoSite data error, failed to decode geodata file: GEOSITE.dat, base error: list github-copilot not found in GEOSITE.dat": "GEOSITE",
		"load GeoSite data error, list category-stun not found": "GEOSITE",
		"[GeoIP] country us not found":                          "GEOIP",
		"country code jp not found in GEOIP.dat":                "GEOIP",
		"provider list games not found":                         "",
		"GeoIP unsupported rule":                                "",
		"proxy not found":                                       "",
		"list x not found in GEOIP.dat":                         "",
	} {
		if kind, _ := missingGeo(errors.New(message)); kind != expected {
			t.Errorf("%s matched %q", message, kind)
		}
	}
}

func geoFixture(t *testing.T, kind, extra string) []byte {
	t.Helper()
	site := &router.GeoSiteList{}
	ip := &router.GeoIPList{}
	for _, code := range []string{"CN", extra} {
		site.Entry = append(site.Entry, &router.GeoSite{CountryCode: code, Domain: []*router.Domain{{Type: router.Domain_Domain, Value: "example.test"}}})
		ip.Entry = append(ip.Entry, &router.GeoIP{CountryCode: code, Cidr: []*router.CIDR{{Ip: []byte{192, 0, 2, 0}, Prefix: 24}}})
	}
	var message proto.Message = site
	if kind == "ip" {
		message = ip
	}
	data, err := proto.Marshal(message)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func TestHarmonyGeoRecovery(t *testing.T) {
	for _, scenario := range []string{"both", "invalid", "absent", "http", "rollback", "repeated"} {
		t.Run(scenario, func(t *testing.T) {
			withRuleSetHome(t)
			geodata.ClearGeoSiteCache()
			geodata.ClearGeoIPCache()
			t.Cleanup(geodata.ClearGeoSiteCache)
			t.Cleanup(geodata.ClearGeoIPCache)
			sitePath, ipPath := C.Path.GeoSite(), C.Path.GeoIP()
			old := geoFixture(t, "site", "old")
			site, ip := geoFixture(t, "site", "new"), geoFixture(t, "ip", "US")
			var count atomic.Int32
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				count.Add(1)
				switch scenario {
				case "invalid":
					w.Write([]byte("not protobuf"))
				case "absent":
					w.Write(old)
				case "http":
					w.WriteHeader(403)
				default:
					if r.URL.Path == "/ip" {
						w.Write(ip)
					} else {
						w.Write(site)
					}
				}
			}))
			defer server.Close()
			content := fmt.Sprintf("geodata-mode: true\ngeox-url:\n  geosite: %s/site?token=private\n  geoip: %s/ip\nrules:\n  - GEOSITE,new,DIRECT\n  - GEOIP,US,DIRECT\n  - MATCH,DIRECT\n", server.URL, server.URL)
			for path, data := range map[string][]byte{sitePath: old, ipPath: geoFixture(t, "ip", "UK"), runningConfigPath(): []byte(content)} {
				if err := os.WriteFile(path, data, 0600); err != nil {
					t.Fatal(err)
				}
			}
			_, first := loadSetupConfig(&SetupParams{})
			if first == nil || !strings.Contains(first.Error(), "list new not found") {
				t.Fatalf("first parse: %v", first)
			}
			rechecks := 0
			cfg, err := recoverMissingGeo(first, func() (*config.Config, error) {
				rechecks++
				if scenario == "rollback" {
					return nil, errors.New("other invalid rule")
				}
				if scenario == "repeated" {
					return nil, first
				}
				return loadSetupConfig(&SetupParams{})
			})
			got, readErr := os.ReadFile(sitePath)
			if readErr != nil {
				t.Fatal(readErr)
			}
			if scenario == "both" {
				if err != nil || cfg == nil || rechecks != 2 || count.Load() != 2 || !bytes.Equal(got, site) {
					t.Fatalf("full recheck: %v, rechecks=%d downloads=%d", err, rechecks, count.Load())
				}
			} else if err == nil || strings.Contains(err.Error(), "private") || !bytes.Equal(got, old) || count.Load() != 1 || rechecks > 1 {
				t.Fatalf("failure handling: %v, rechecks=%d downloads=%d", err, rechecks, count.Load())
			}
		})
	}
}
