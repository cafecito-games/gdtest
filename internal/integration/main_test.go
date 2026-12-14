package integration_test

import (
	"fmt"
	"os"
	"path/filepath"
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

// originalEnvironment captures the pre-isolation process environment so
// `go build` can reuse the host Go module and build caches instead of
// downloading read-only modules into isolatedHome.
var originalEnvironment []string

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
	originalEnvironment = append([]string(nil), os.Environ()...)
	root, err := cache.DefaultRoot()
	if err != nil {
		fmt.Fprintf(os.Stderr, "integration: locate the real user cache: %v\n", err)
		os.Exit(1)
	}
	realUserCacheRoot = root
	home, err := isolateUserDirectories()
	if err != nil {
		fmt.Fprintf(os.Stderr, "integration: %v\n", err)
		os.Exit(1)
	}
	isolatedHome = home
	code := m.Run()
	if err := os.RemoveAll(home); err != nil {
		fmt.Fprintf(os.Stderr, "integration: remove the isolated user directory: %v\n", err)
	}
	os.Exit(code)
}

// isolateUserDirectories creates the throwaway per-user directory and points
// this process at it, returning its absolute path. os.MkdirTemp passes TMPDIR
// through as it was given, and the directory lookups refuse a relative
// location, so the path is resolved before it is installed. A directory that
// could not be installed is removed again rather than left behind.
func isolateUserDirectories() (string, error) {
	created, err := os.MkdirTemp("", "gdtest-integration-home-")
	if err != nil {
		return "", fmt.Errorf("create an isolated user directory: %w", err)
	}
	home, err := filepath.Abs(created)
	if err == nil {
		err = testhome.Redirect(home)
	}
	if err != nil {
		_ = os.RemoveAll(created)
		return "", err
	}
	return home, nil
}
