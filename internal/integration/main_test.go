package integration_test

import (
	"fmt"
	"os"
	"testing"

	"github.com/cafecito-games/gdtest/internal/cache"
	"github.com/cafecito-games/gdtest/internal/testcache"
)

// realUserCacheRoot is where this machine's gdtest cache lives, recorded
// before isolation so a test can prove the suite never reaches it.
var realUserCacheRoot string

// isolatedCacheHome is the throwaway user cache home that every test in this
// package, and every process one of them starts, publishes into.
var isolatedCacheHome string

// TestMain redirects the user cache for the whole package. These tests drive
// the real orchestration, which publishes analysis artifacts and, once a
// daemon is involved, sweeps expired ones; inheriting the developer's cache
// location would let a run evict artifacts belonging to unrelated builds, and
// would also make a run non-hermetic by letting it hit an artifact an earlier
// unrelated run wrote. Isolating here rather than per test means a test added
// later cannot forget to do it, and it covers a child process that execs the
// binary, because such a process inherits this environment.
func TestMain(m *testing.M) {
	root, err := cache.DefaultRoot()
	if err != nil {
		fmt.Fprintf(os.Stderr, "integration: locate the real user cache: %v\n", err)
		os.Exit(1)
	}
	realUserCacheRoot = root
	cacheHome, err := os.MkdirTemp("", "gdtest-integration-cache-")
	if err != nil {
		fmt.Fprintf(os.Stderr, "integration: create an isolated user cache: %v\n", err)
		os.Exit(1)
	}
	isolatedCacheHome = cacheHome
	if err := testcache.Redirect(cacheHome); err != nil {
		fmt.Fprintf(os.Stderr, "integration: %v\n", err)
		os.Exit(1)
	}
	code := m.Run()
	if err := os.RemoveAll(cacheHome); err != nil {
		fmt.Fprintf(os.Stderr, "integration: remove the isolated user cache: %v\n", err)
	}
	os.Exit(code)
}
