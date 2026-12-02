package app

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/cafecito-games/gdtest/internal/cache"
	"github.com/cafecito-games/gdtest/internal/config"
	"github.com/cafecito-games/gdtest/internal/version"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// seedCacheEntry publishes one artifact of the given class and backdates it.
func seedCacheEntry(t *testing.T, root, namespace, class, seed string, age time.Duration) string {
	t.Helper()
	store, err := cache.Open(filepath.Join(root, namespace), 1<<20)
	require.NoError(t, err)
	section, err := store.Section(class)
	require.NoError(t, err)
	key := cache.Key("tool", "parser", []byte(class), []byte(seed))
	require.NoError(t, section.Put(context.Background(), key, []byte(seed)))
	name := filepath.Join(root, namespace, class, key[:2], key+".json")
	stamp := time.Now().Add(-age)
	require.NoError(t, os.Chtimes(name, stamp, stamp))
	return name
}

// isolateUserCache points os.UserCacheDir at a temporary directory, so a test
// that drives the deleting cache command through Run can never reach the
// developer's real cache. Writing a test that did so once destroyed a 6.5 GB
// cache on a development machine.
func isolateUserCache(t *testing.T) {
	t.Helper()
	temporary := t.TempDir()
	t.Setenv("XDG_CACHE_HOME", temporary)
	t.Setenv("HOME", temporary)
	t.Setenv("LocalAppData", temporary)
}

func TestCacheHelpDescribesEveryCacheCommand(t *testing.T) {
	t.Parallel()
	var stdout bytes.Buffer
	var stderr bytes.Buffer

	exitCode := Run(context.Background(), []string{"cache", "--help"}, IO{Out: &stdout, Err: &stderr})

	require.Equal(t, ExitOK, exitCode)
	assert.Empty(t, stderr.String())
	for _, subcommand := range []string{"path", "size", "clear", "sweep"} {
		assert.Contains(t, stdout.String(), subcommand)
	}
}

func TestCacheSizeReportsNamespacesLargestFirst(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	seedCacheEntry(t, root, "small", "ast", "a", time.Minute)
	seedCacheEntry(t, root, "big", "manifest", "payload-that-is-much-longer", time.Minute)
	var stdout bytes.Buffer

	require.NoError(t, cacheSize(context.Background(), root, IO{Out: &stdout}))

	output := stdout.String()
	assert.Contains(t, output, "cache_root: "+root)
	assert.Contains(t, output, "cache_entries: 2")
	assert.Contains(t, output, "namespace: big")
	assert.Contains(t, output, "namespace: small")
	assert.Less(
		t, bytes.Index(stdout.Bytes(), []byte("namespace: big")),
		bytes.Index(stdout.Bytes(), []byte("namespace: small")),
		"the largest namespace is the one worth reclaiming, so it comes first",
	)
}

func TestCacheClearRemovesEverythingAndReportsReclaim(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	entry := seedCacheEntry(t, root, "build1", "ast", "a", time.Minute)
	var stdout bytes.Buffer

	require.NoError(t, cacheClear(context.Background(), root, cache.ClearOptions{}, IO{Out: &stdout}))

	assert.NoFileExists(t, entry)
	assert.Contains(t, stdout.String(), "removed_entries: 1")
	assert.Contains(t, stdout.String(), "removed_namespaces: 1")
}

func TestCacheClearOlderThanKeepsRecentEntries(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	recent := seedCacheEntry(t, root, "build1", "ast", "recent", time.Minute)
	stale := seedCacheEntry(t, root, "build1", "ast", "stale", 72*time.Hour)
	var stdout bytes.Buffer

	require.NoError(t, cacheClear(
		context.Background(), root,
		cache.ClearOptions{OlderThan: 48 * time.Hour}, IO{Out: &stdout},
	))

	assert.FileExists(t, recent)
	assert.NoFileExists(t, stale)
	assert.Contains(t, stdout.String(), "removed_entries: 1")
}

func TestCacheSweepAppliesConfiguredRetention(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	tree := seedCacheEntry(t, root, "build1", cache.ClassAST, "tree", 48*time.Hour)
	manifest := seedCacheEntry(t, root, "build1", cache.ClassManifest, "manifest", 48*time.Hour)
	var stdout bytes.Buffer

	// The manifest is past its shorter bound while the tree is inside its own.
	policy := cache.Policy{Classes: map[string]cache.Retention{
		cache.ClassAST:      {MaxAge: 7 * 24 * time.Hour},
		cache.ClassManifest: {MaxAge: 24 * time.Hour},
	}}

	require.NoError(t, cacheSweep(context.Background(), root, policy, IO{Out: &stdout}))

	assert.FileExists(t, tree)
	assert.NoFileExists(t, manifest)
	assert.Contains(t, stdout.String(), "removed_entries: 1")
	assert.Contains(t, stdout.String(), "remaining_entries: 1")
}

func TestCachePathPrintsTheSweptRoot(t *testing.T) {
	isolateUserCache(t)
	var stdout bytes.Buffer
	require.NoError(t, cachePath(IO{Out: &stdout}))
	expected, err := cache.DefaultRoot()
	require.NoError(t, err)
	assert.Equal(t, expected+"\n", stdout.String())
}

func TestCacheSummaryReportsTotalsForDoctor(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	seedCacheEntry(t, root, "build1", cache.ClassAST, "a", time.Minute)
	seedCacheEntry(t, root, "build1", cache.ClassManifest, "b", time.Minute)

	footprint, err := cache.Usage(context.Background(), root)
	require.NoError(t, err)
	summary := cacheSummary(footprint)

	assert.Contains(t, summary, "cache_root: "+root)
	assert.Contains(t, summary, "cache_entries: 2")
	assert.Regexp(t, `cache_bytes: [1-9][0-9]*\n`, summary)
	assert.NotContains(t, summary, "namespace:", "doctor reports totals, not a breakdown")
}

func TestRetentionPolicyMapsConfigurationToClassBounds(t *testing.T) {
	t.Parallel()
	userConfig := config.UserDefaults()
	userConfig.CacheMaxAge = config.Duration(48 * time.Hour)
	userConfig.CacheManifestMaxAge = config.Duration(2 * time.Hour)
	userConfig.CacheMaxBytes = 4096

	policy := retentionPolicy(userConfig)

	assert.Equal(t, 48*time.Hour, policy.Classes[cache.ClassAST].MaxAge)
	assert.Equal(t, 2*time.Hour, policy.Classes[cache.ClassManifest].MaxAge)
	assert.Equal(t, int64(4096), policy.MaxBytes)
	// Entries from an older cache layout carry no class, so they fall to the
	// default rather than living forever.
	assert.Equal(t, 48*time.Hour, policy.Default.MaxAge)
	// The running build is publishing into its own namespace, so a sweep must
	// never remove that directory out from under it.
	assert.Equal(t, version.BuildID(), policy.CurrentNamespace)
}

func TestCacheClearRejectsACutoffFinerThanRecencyTracking(t *testing.T) {
	isolateUserCache(t)
	var stdout bytes.Buffer
	var stderr bytes.Buffer

	// A hit only refreshes an entry's recency once per grace period, so a
	// shorter cutoff would delete entries used seconds ago while promising to
	// keep them.
	exitCode := Run(
		context.Background(), []string{"cache", "clear", "--older-than", "30s"},
		IO{Out: &stdout, Err: &stderr},
	)

	require.Equal(t, ExitError, exitCode)
	assert.Contains(t, stderr.String(), "--older-than")
	assert.Empty(t, stdout.String(), "nothing may be removed when the cutoff is refused")
}

func TestCacheClearAcceptsACutoffAtTheRecencyGrace(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	recent := seedCacheEntry(t, root, "build1", cache.ClassAST, "recent", 0)
	var stdout bytes.Buffer

	require.NoError(t, cacheClear(
		context.Background(), root,
		cache.ClearOptions{OlderThan: cache.RecencyGrace}, IO{Out: &stdout},
	))

	assert.FileExists(t, recent)
}

func TestCacheClearRejectsCutoffsBelowTheSupportedMinimum(t *testing.T) {
	isolateUserCache(t)
	// A hit records recency at most once per grace period, so a cutoff must stay
	// far enough above it that the promise to keep recently used entries holds.
	for _, cutoff := range []string{"0", "30s", "1m", "-5m"} {
		var stdout bytes.Buffer
		var stderr bytes.Buffer

		exitCode := Run(
			context.Background(), []string{"cache", "clear", "--older-than", cutoff},
			IO{Out: &stdout, Err: &stderr},
		)

		assert.Equal(t, ExitError, exitCode, "cutoff %q must be refused", cutoff)
		assert.Empty(t, stdout.String(), "nothing may be removed for cutoff %q", cutoff)
	}
}

func TestCacheClearWithoutACutoffStillRemovesEverything(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	entry := seedCacheEntry(t, root, "build1", cache.ClassAST, "recent", 0)
	var stdout bytes.Buffer

	// An omitted cutoff is not a zero cutoff: it means remove everything.
	require.NoError(t, cacheClear(context.Background(), root, cache.ClearOptions{}, IO{Out: &stdout}))

	assert.NoFileExists(t, entry)
	assert.Contains(t, stdout.String(), "removed_entries: 1")
}

func TestCacheClearRejectsAnExplicitlyEmptyNamespace(t *testing.T) {
	isolateUserCache(t)
	var stdout bytes.Buffer
	var stderr bytes.Buffer

	// A script whose variable expands to nothing must not silently widen from
	// one build namespace to every one of them.
	exitCode := Run(
		context.Background(), []string{"cache", "clear", "--namespace="},
		IO{Out: &stdout, Err: &stderr},
	)

	require.Equal(t, ExitError, exitCode)
	assert.Contains(t, stderr.String(), "--namespace")
	assert.Empty(t, stdout.String())
}

func TestCacheSizeTotalsAgreeWithItsNamespaceRows(t *testing.T) {
	t.Parallel()
	footprint := cache.Footprint{
		Root: "/cache/gdtest",
		Namespaces: []cache.NamespaceUsage{
			{Namespace: "big", Entries: 3, Bytes: 300},
			{Namespace: "small", Entries: 2, Bytes: 20},
		},
		DaemonBytes: 7,
	}

	// One measurement formats both the totals and the rows, so they cannot
	// disagree when another process clears a namespace mid-command.
	output := formatFootprint(footprint)

	assert.Contains(t, output, "cache_root: /cache/gdtest")
	assert.Contains(t, output, "cache_entries: 5")
	assert.Contains(t, output, "cache_bytes: 320")
	assert.Contains(t, output, "daemon_bytes: 7")
	assert.Contains(t, output, "namespace: big entries=3 bytes=300")
	assert.Contains(t, output, "namespace: small entries=2 bytes=20")
}
