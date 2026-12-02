package integration_test

import (
	"fmt"
	"os"
	"testing"

	"github.com/cafecito-games/gdtest/internal/cache"
	"github.com/cafecito-games/gdtest/internal/testhome"
)

// realUserCacheRoot is where this machine's gdtest cache lives, recorded
// before isolation so a test can prove the suite never reaches it.
var realUserCacheRoot string

// isolatedHome is the throwaway per-user directory that every test in this
// package, and every process one of them starts, reads and writes.
var isolatedHome string

// TestMain redirects the per-user directories for the whole package. These
// tests drive the real orchestration, which publishes analysis artifacts and,
// once a daemon is involved, sweeps expired ones; inheriting the developer's
// cache location would let a run evict artifacts belonging to unrelated
// builds, and inheriting their configuration would make retention and worker
// bounds depend on whoever ran the suite. Either way a run would also stop
// being hermetic, since it could hit an artifact an earlier unrelated run
// wrote. Isolating here rather than per test means a test added later cannot
// forget to do it, and it covers a child process that execs the binary,
// because such a process inherits this environment.
func TestMain(m *testing.M) {
	root, err := cache.DefaultRoot()
	if err != nil {
		fmt.Fprintf(os.Stderr, "integration: locate the real user cache: %v\n", err)
		os.Exit(1)
	}
	realUserCacheRoot = root
	home, err := os.MkdirTemp("", "gdtest-integration-home-")
	if err != nil {
		fmt.Fprintf(os.Stderr, "integration: create an isolated user directory: %v\n", err)
		os.Exit(1)
	}
	isolatedHome = home
	if err := testhome.Redirect(home); err != nil {
		fmt.Fprintf(os.Stderr, "integration: %v\n", err)
		os.Exit(1)
	}
	code := m.Run()
	if err := os.RemoveAll(home); err != nil {
		fmt.Fprintf(os.Stderr, "integration: remove the isolated user directory: %v\n", err)
	}
	os.Exit(code)
}
