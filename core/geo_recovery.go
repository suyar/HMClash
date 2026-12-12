package core

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"regexp"
	"strings"
	"time"

	"github.com/metacubex/mihomo/component/geodata"
	mhttp "github.com/metacubex/mihomo/component/http"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"go.yaml.in/yaml/v3"
)

// Match the standard and memconservative loaders, never arbitrary rule,
// provider or YAML errors containing the words "not found".
var missingGeoCategory = regexp.MustCompile(`(?i)(list|country(?: code)?) ([a-z0-9_.!-]+) not found(?: in (geosite|geoip)\.dat)?$`)

func missingGeo(err error) (string, string) {
	msg := strings.ToLower(err.Error())
	m := missingGeoCategory.FindStringSubmatch(msg)
	if m == nil {
		return "", ""
	}
	kind := "GEOIP"
	if m[1] == "list" {
		kind = "GEOSITE"
	}
	if m[3] != "" && !strings.EqualFold(m[3], kind) ||
		m[3] == "" && !strings.Contains(msg, strings.ToLower(kind)) {
		return "", ""
	}
	return kind, m[2]
}

func fetchGeoCandidate(link, kind, category string) ([]byte, error) {
	u, err := url.Parse(link)
	if err != nil || u.Hostname() == "" || u.User != nil || (u.Scheme != "http" && u.Scheme != "https") {
		return nil, errors.New("invalid database URL")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	response, err := mhttp.HttpRequest(ctx, link, "GET", nil, nil)
	if err != nil {
		// A transport error can include a private subscription URL.
		return nil, errors.New("database download failed")
	}
	defer response.Body.Close()
	if response.StatusCode != 200 {
		return nil, fmt.Errorf("database download returned HTTP %d", response.StatusCode)
	}
	const maxBytes = 64 << 20
	data, err := io.ReadAll(io.LimitReader(response.Body, maxBytes+1))
	if err != nil || len(data) == 0 || len(data) > maxBytes {
		return nil, errors.New("invalid database response")
	}
	loader, err := geodata.GetGeoDataLoader("standard")
	if err != nil {
		return nil, err
	}
	// CN is also required by mihomo's startup integrity check.
	for _, code := range []string{category, "cn"} {
		if kind == "GEOSITE" {
			_, err = loader.LoadSiteByBytes(data, code)
		} else {
			_, err = loader.LoadIPByBytes(data, code)
		}
		if err != nil {
			return nil, fmt.Errorf("invalid %s or missing category %s", kind, code)
		}
	}
	return data, nil
}

// ParseRawConfig rolls back its temporary geodata globals on failure. Read
// the actual merged document, including the selected policy, for this retry.
func recoverMissingGeo(first error, reload func() (*config.Config, error)) (*config.Config, error) {
	if kind, _ := missingGeo(first); kind == "" {
		return nil, first
	}
	var sources struct {
		URLs map[string]string `yaml:"geox-url"`
	}
	data, err := os.ReadFile(runningConfigPath())
	if err != nil || yaml.Unmarshal(data, &sources) != nil {
		return nil, first
	}
	return retryGeo(first, sources.URLs, reload)
}

func retryGeo(parseErr error, urls map[string]string, reload func() (*config.Config, error)) (cfg *config.Config, err error) {
	kind, category := missingGeo(parseErr)
	key := strings.ToLower(kind)
	link := urls[key]
	if kind == "" || link == "" || !claimGeoUpdate(kind) {
		return nil, parseErr
	}
	delete(urls, key) // at most one download per database per profile apply
	defer releaseGeoUpdate(kind)
	onGeoUpdate(kind, true, false, nil)
	defer func() { onGeoUpdate(kind, false, false, err) }()
	candidate, err := fetchGeoCandidate(link, kind, category)
	if err != nil {
		return nil, fmt.Errorf("%w (%s refresh: %v)", parseErr, kind, err)
	}
	path, clearCache := C.Path.GeoSite(), geodata.ClearGeoSiteCache
	if kind == "GEOIP" {
		path, clearCache = C.Path.GeoIP(), geodata.ClearGeoIPCache
	}
	previous, err := os.ReadFile(path)
	if err != nil {
		return nil, errors.Join(parseErr, err)
	}
	if err = writeRuleSetFile(path, candidate); err != nil {
		return nil, errors.Join(parseErr, err)
	}
	clearCache()
	cfg, err = reload()
	if err != nil {
		cfg, err = retryGeo(err, urls, reload)
	}
	if err != nil {
		// A new list can omit another category the same profile needs.
		err = errors.Join(err, writeRuleSetFile(path, previous))
		clearCache()
	}
	return cfg, err
}
