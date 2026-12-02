// Package testhome isolates the per-user directories gdtest resolves, so no
// test can read, publish into, or sweep the developer's own state. It is the
// single place that records which environment variables locate them, because
// getting that set wrong once destroyed a 6.5 GB cache on a development
// machine.
//
// Two directories matter. os.UserCacheDir holds the analysis cache, which the
// daemon sweeps and which a test must therefore never share. os.UserConfigDir
// holds user-level configuration, which sets the retention ages and worker
// bounds the daemon enforces, so a test that inherited it would behave
// according to whoever ran it.
package testhome

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

// variables is every environment variable os.UserCacheDir or os.UserConfigDir
// consults on a platform gdtest supports: the XDG variables on Unix, HOME on
// macOS, where both directories live below it and the XDG variables are
// ignored, and LocalAppData and AppData on Windows. All of them are
// redirected together, so isolation does not depend on the host the test
// happens to run on.
var variables = []string{
	"XDG_CACHE_HOME", "XDG_CONFIG_HOME", "HOME", "LocalAppData", "AppData",
}

// Isolate points the per-user directories at a throwaway directory for the
// duration of t and returns that directory. It also covers a child process
// that inherits this process's environment, but not one whose Env is assigned
// explicitly; that one needs Environment.
func Isolate(t *testing.T) string {
	t.Helper()
	home := throwawayDirectory(t)
	for _, name := range variables {
		t.Setenv(name, home)
	}
	return home
}

// Environment returns a copy of this process's environment whose per-user
// directories live in a throwaway directory, for a child process that is
// given an explicit Env. A daemon the child starts inherits the redirection in
// turn. Later assignments win in a child process, so this process's own values
// are overridden rather than filtered out.
func Environment(t *testing.T) []string {
	t.Helper()
	home := throwawayDirectory(t)
	isolated := os.Environ()
	for _, name := range variables {
		isolated = append(isolated, name+"="+home)
	}
	return isolated
}

// throwawayDirectory returns an absolute throwaway directory. t.TempDir()
// passes GOTMPDIR through as it was given, and os.UserCacheDir refuses a
// relative location rather than resolving it, so the path has to be made
// absolute here or isolation fails for anyone whose GOTMPDIR is relative.
func throwawayDirectory(t *testing.T) string {
	t.Helper()
	absolute, err := filepath.Abs(t.TempDir())
	if err != nil {
		t.Fatalf("absolute throwaway directory: %v", err)
	}
	return absolute
}

// Redirect points this process's per-user directories at home for good. It
// exists for TestMain, which runs before any test has a *testing.T, and which
// is the only way to isolate every test in a package including ones added
// later.
func Redirect(home string) error {
	if !filepath.IsAbs(home) {
		return fmt.Errorf("isolated user directory %q must be absolute", home)
	}
	for _, name := range variables {
		if err := os.Setenv(name, home); err != nil {
			return fmt.Errorf("redirect %s to isolate the user directories: %w", name, err)
		}
	}
	return nil
}
