package integration_test

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/cafecito-games/gdtest/internal/app"
	"github.com/cafecito-games/gdtest/internal/cache"
	"github.com/cafecito-games/gdtest/internal/config"
	"github.com/cafecito-games/gdtest/internal/daemon"
	"github.com/cafecito-games/gdtest/internal/testhome"
	"github.com/cafecito-games/gdtest/internal/version"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// requireInsideHome fails unless path lives inside the throwaway per-user
// directory home, which is the property every test here depends on.
func requireInsideHome(t *testing.T, home string, path string, what string) {
	t.Helper()
	require.NotEmpty(t, home, "the test must install an isolated per-user directory")
	require.True(
		t, strings.HasPrefix(path, home+string(os.PathSeparator)),
		"%s resolved to %s, which is outside the isolated directory %s", what, path, home,
	)
	require.NotEqual(t, realUserCacheRoot, path, "%s resolved to the developer's real cache", what)
}

func TestIntegrationSuitePublishesOnlyIntoAnIsolatedUserCache(t *testing.T) {
	root, err := cache.DefaultRoot()
	require.NoError(t, err)
	requireInsideHome(t, isolatedHome, root, "the analysis cache root")

	namespace, err := daemon.DefaultNamespace()
	require.NoError(t, err)
	requireInsideHome(t, isolatedHome, namespace.Root, "the daemon namespace")

	configuration, err := config.UserPath()
	require.NoError(t, err)
	requireInsideHome(t, isolatedHome, configuration, "the user configuration path")
}

// TestDaemonStartupSweepCannotReachTheRealUserCache starts a real daemon,
// whose janitor sweeps the analysis cache on startup, and proves the sweep
// deletes only throwaway entries. Without package-wide isolation this test
// would reclaim entries belonging to unrelated builds on the machine running
// it, which is exactly the hazard it exists to keep closed.
func TestDaemonStartupSweepCannotReachTheRealUserCache(t *testing.T) {
	// A sweep is paced by a marker in the cache root and retention ages come
	// from user configuration, so this test takes a per-user directory of its
	// own rather than the package's: sharing it would make a repeated run
	// (go test -count=2) wait for a sweep the marker suppresses.
	home := testhome.Isolate(t)
	isolatedRoot, err := cache.DefaultRoot()
	require.NoError(t, err)
	requireInsideHome(t, home, isolatedRoot, "the analysis cache root")
	expired := seedExpiredCacheEntry(t, isolatedRoot)

	ctx, cancel := context.WithCancel(context.Background())
	served := make(chan int, 1)
	go func() {
		var output, diagnostics bytes.Buffer
		served <- app.Run(ctx, []string{"daemon", "serve"}, app.IO{Out: &output, Err: &diagnostics})
	}()
	t.Cleanup(func() {
		cancel()
		select {
		case <-served:
		case <-time.After(30 * time.Second):
			t.Error("the daemon did not stop after its context was cancelled")
		}
	})

	require.Eventually(t, func() bool {
		statusCtx, cancelStatus := context.WithTimeout(ctx, 5*time.Second)
		defer cancelStatus()
		var output, diagnostics bytes.Buffer
		return app.Run(statusCtx, []string{"daemon", "status"}, app.IO{Out: &output, Err: &diagnostics}) == app.ExitOK
	}, 30*time.Second, 50*time.Millisecond, "a real daemon must answer on the isolated namespace socket")

	assert.Eventually(t, func() bool {
		_, statErr := os.Stat(expired)
		return os.IsNotExist(statErr)
	}, 30*time.Second, 50*time.Millisecond, "the daemon's startup sweep must reclaim an expired entry")

	// Nothing this build writes may appear in the real cache. Its namespace is
	// a digest of this exact test executable, so a namespace under either name
	// there could only come from a run that escaped isolation. The real root's
	// entry counts are not asserted: another project's daemon publishes and
	// sweeps there on its own cadence, which would make that a flaky check.
	//
	// The sweep above also proves the daemon read the isolated configuration:
	// a 30-day-old artifact survives the seven-day default only if a
	// developer's own longer retention leaked in.
	assert.NoDirExists(
		t, filepath.Join(realUserCacheRoot, version.BuildID()),
		"this build must publish analysis artifacts into the isolated cache only",
	)
	assert.NoDirExists(
		t, filepath.Join(realUserCacheRoot, "daemons", strconv.Itoa(daemon.ProtocolVersion), version.BuildID()),
		"this build must serve the daemon from the isolated cache only",
	)
}

// seedExpiredCacheEntry publishes one artifact older than the default
// retention bound into a namespace no build owns, so a sweep must reclaim it.
func seedExpiredCacheEntry(t *testing.T, root string) string {
	t.Helper()
	const namespace = "expiredfixturebuild"
	const class = cache.ClassAST
	store, err := cache.Open(filepath.Join(root, namespace), 1<<20)
	require.NoError(t, err)
	section, err := store.Section(class)
	require.NoError(t, err)
	key := cache.Key("gdtest", "integration", []byte(class), []byte("expired"))
	require.NoError(t, section.Put(context.Background(), key, []byte("expired")))
	path := filepath.Join(root, namespace, class, key[:2], key+".json")
	stamp := time.Now().Add(-30 * 24 * time.Hour)
	require.NoError(t, os.Chtimes(path, stamp, stamp))
	return path
}
