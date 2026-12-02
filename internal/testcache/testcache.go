// Package testcache isolates the user cache directory for tests, so no test
// can read, publish into, or sweep the developer's real gdtest cache. It is
// the single place that records which environment variables os.UserCacheDir
// consults, because getting that set wrong once destroyed a 6.5 GB cache on a
// development machine.
package testcache

import (
	"fmt"
	"os"
	"testing"
)

// variables is every environment variable os.UserCacheDir consults on a
// platform gdtest supports: XDG_CACHE_HOME on Unix, HOME on macOS, where the
// user cache is $HOME/Library/Caches and XDG_CACHE_HOME is ignored, and
// LocalAppData on Windows. All of them are redirected together, so isolation
// does not depend on the host the test happens to run on.
var variables = []string{"XDG_CACHE_HOME", "HOME", "LocalAppData"}

// Isolate points os.UserCacheDir at a throwaway directory for the duration of
// t and returns that directory. It also covers a child process that inherits
// this process's environment, but not one whose Env is assigned explicitly;
// that one needs Environment.
func Isolate(t *testing.T) string {
	t.Helper()
	cacheHome := t.TempDir()
	for _, name := range variables {
		t.Setenv(name, cacheHome)
	}
	return cacheHome
}

// Environment returns a copy of this process's environment whose user cache
// lives in a throwaway directory, for a child process that is given an
// explicit Env. A daemon the child starts inherits the redirection in turn.
// Later assignments win in a child process, so this process's own values are
// overridden rather than filtered out.
func Environment(t *testing.T) []string {
	t.Helper()
	cacheHome := t.TempDir()
	isolated := os.Environ()
	for _, name := range variables {
		isolated = append(isolated, name+"="+cacheHome)
	}
	return isolated
}

// Redirect points this process's os.UserCacheDir at cacheHome for good. It
// exists for TestMain, which runs before any test has a *testing.T, and which
// is the only way to isolate every test in a package including ones added
// later.
func Redirect(cacheHome string) error {
	for _, name := range variables {
		if err := os.Setenv(name, cacheHome); err != nil {
			return fmt.Errorf("redirect %s to isolate the user cache: %w", name, err)
		}
	}
	return nil
}
