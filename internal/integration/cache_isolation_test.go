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
	"github.com/cafecito-games/gdtest/internal/daemon"
	"github.com/cafecito-games/gdtest/internal/version"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// requireIsolatedPath fails unless path lives inside the throwaway user cache
// this package installed, which is the property every test here depends on.
func requireIsolatedPath(t *testing.T, path string, what string) {
	t.Helper()
	require.NotEmpty(t, isolatedCacheHome, "TestMain must install an isolated user cache")
	require.True(
		t, strings.HasPrefix(path, isolatedCacheHome+string(os.PathSeparator)),
		"%s resolved to %s, which is outside the isolated user cache %s", what, path, isolatedCacheHome,
	)
	require.NotEqual(t, realUserCacheRoot, path, "%s resolved to the developer's real cache", what)
}

func TestIntegrationSuitePublishesOnlyIntoAnIsolatedUserCache(t *testing.T) {
	root, err := cache.DefaultRoot()
	require.NoError(t, err)
	requireIsolatedPath(t, root, "the analysis cache root")

	namespace, err := daemon.DefaultNamespace()
	require.NoError(t, err)
	requireIsolatedPath(t, namespace.Root, "the daemon namespace")
}

// TestDaemonStartupSweepCannotReachTheRealUserCache starts a real daemon,
// whose janitor sweeps the analysis cache on startup, and proves the sweep
// deletes only throwaway entries. Without package-wide isolation this test
// would reclaim entries belonging to unrelated builds on the machine running
// it, which is exactly the hazard it exists to keep closed.
func TestDaemonStartupSweepCannotReachTheRealUserCache(t *testing.T) {
	isolatedRoot, err := cache.DefaultRoot()
	require.NoError(t, err)
	requireIsolatedPath(t, isolatedRoot, "the analysis cache root")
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
	assert.NoDirExists(
		t, filepath.Join(realUserCacheRoot, version.BuildID()),
		"this build must publish analysis artifacts into the isolated cache only",
	)
	assert.NoDirExists(
		t, filepath.Join(realUserCacheRoot, "daemons", strconv.Itoa(daemon.ProtocolVersion), version.BuildID()),
		"this build must serve the daemon from the isolated cache only",
	)
}

// seedExpiredCacheEntry publishes one artifact older than any retention bound
// into a namespace no build owns, so a sweep must reclaim it.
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
