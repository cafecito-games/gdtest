package config

import (
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/cafecito-games/gdtest/internal/cache"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestLoadUserDefaultsAndStrictOverrides(t *testing.T) {
	t.Parallel()

	missing := filepath.Join(t.TempDir(), "missing.json")
	defaults, err := loadUserFile(missing)
	require.NoError(t, err)
	assert.Equal(t, 4, defaults.MaxWorkers)
	assert.Equal(t, 30*time.Minute, time.Duration(defaults.WorkerMaxAge))

	filename := filepath.Join(t.TempDir(), UserFilename)
	require.NoError(t, os.WriteFile(filename, []byte(`{
  "max_workers": 2,
  "memory_budget_mb": 1024,
  "worker_max_age": "10m",
  "log_level": "debug",
  "godot": "godot-custom"
}`), 0o600))
	configured, err := loadUserFile(filename)
	require.NoError(t, err)
	assert.Equal(t, 2, configured.MaxWorkers)
	assert.Equal(t, 1024, configured.MemoryBudgetMB)
	assert.Equal(t, 10*time.Minute, time.Duration(configured.WorkerMaxAge))
	assert.Equal(t, "debug", configured.LogLevel)
	assert.Equal(t, "godot-custom", configured.Godot)

	require.NoError(t, os.WriteFile(filename, []byte(`{"unknown": true}`), 0o600))
	_, err = loadUserFile(filename)
	require.ErrorContains(t, err, "unknown field")
}

func TestLoadUserCacheRetentionDefaultsAndOverrides(t *testing.T) {
	t.Parallel()

	defaults, err := loadUserFile(filepath.Join(t.TempDir(), "missing.json"))
	require.NoError(t, err)
	assert.Equal(t, 7*24*time.Hour, time.Duration(defaults.CacheMaxAge))
	// Aggregate manifests dominate cache bytes and are superseded by any edit,
	// so they expire far sooner than reusable parsed trees.
	assert.Equal(t, 24*time.Hour, time.Duration(defaults.CacheManifestMaxAge))
	assert.Equal(t, int64(2<<30), defaults.CacheMaxBytes)

	filename := filepath.Join(t.TempDir(), UserFilename)
	require.NoError(t, os.WriteFile(filename, []byte(`{
  "cache_max_age": "48h",
  "cache_manifest_max_age": "30m",
  "cache_max_bytes": 1048576
}`), 0o600))
	configured, err := loadUserFile(filename)
	require.NoError(t, err)
	assert.Equal(t, 48*time.Hour, time.Duration(configured.CacheMaxAge))
	assert.Equal(t, 30*time.Minute, time.Duration(configured.CacheManifestMaxAge))
	assert.Equal(t, int64(1048576), configured.CacheMaxBytes)
}

func TestUserRejectsUnusableCacheRetention(t *testing.T) {
	t.Parallel()

	for name, mutate := range map[string]func(*User){
		"zero age":          func(c *User) { c.CacheMaxAge = 0 },
		"negative age":      func(c *User) { c.CacheMaxAge = Duration(-time.Hour) },
		"zero manifest age": func(c *User) { c.CacheManifestMaxAge = 0 },
		"negative bytes":    func(c *User) { c.CacheMaxBytes = -1 },
	} {
		configured := UserDefaults()
		mutate(&configured)
		assert.Error(t, configured.Validate(), name)
	}
}

func TestUserRejectsCacheAgeTooShortToMeasureLastUse(t *testing.T) {
	t.Parallel()

	for name, mutate := range map[string]func(*User){
		"tree age below floor":     func(c *User) { c.CacheMaxAge = Duration(time.Minute) },
		"manifest age below floor": func(c *User) { c.CacheManifestMaxAge = Duration(2 * time.Minute) },
	} {
		configured := UserDefaults()
		mutate(&configured)
		assert.ErrorContains(t, configured.Validate(), "at least", name)
	}

	// A cache hit only refreshes recency once per grace period, so an age must
	// stay well above it or entries expire while still in daily use.
	assert.GreaterOrEqual(t, MinimumCacheAge, 10*cache.RecencyGrace)

	configured := UserDefaults()
	configured.CacheManifestMaxAge = Duration(30 * time.Minute)
	assert.NoError(t, configured.Validate(), "a 30 minute manifest age must stay supported")
}
