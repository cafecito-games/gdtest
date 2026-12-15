package doubles

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/cafecito-games/gdtest/internal/config"
)

// writeProject creates a project under a fresh temporary root. Keys are
// project-relative slash paths.
func writeProject(t *testing.T, files map[string]string) string {
	t.Helper()
	root := t.TempDir()
	for name, content := range files {
		full := filepath.Join(root, filepath.FromSlash(name))
		require.NoError(t, os.MkdirAll(filepath.Dir(full), 0o755))
		require.NoError(t, os.WriteFile(full, []byte(content), 0o600))
	}
	return root
}

// caseInsensitiveFileSystem reports whether directory's filesystem resolves two
// paths differing only in case to the same file, as APFS and NTFS do by default.
// Tests that need two such paths to name distinct files, or that simulate the
// aliasing with a hard link, only hold on a case-sensitive host.
func caseInsensitiveFileSystem(t *testing.T, directory string) bool {
	t.Helper()
	probe := filepath.Join(directory, ".gdtest-case-probe")
	require.NoError(t, os.WriteFile(probe, nil, 0o600))
	_, err := os.Lstat(filepath.Join(directory, ".GDTEST-CASE-PROBE"))
	// The probe goes away before the caller indexes the project, so it never
	// becomes an input to the behaviour under test.
	require.NoError(t, os.Remove(probe))
	if errors.Is(err, fs.ErrNotExist) {
		return false
	}
	require.NoError(t, err)
	return true
}

// buildProject indexes a fresh project and fails the test when the index itself
// reports diagnostics.
func buildProject(t *testing.T, files map[string]string) *Index {
	t.Helper()
	index, diagnostics := BuildIndex(writeProject(t, files), nil)
	require.Empty(t, diagnostics)
	require.NotNil(t, index)
	return index
}

// analyzeEntry analyzes an entry against a fresh project and fails the test on
// index diagnostics, so each test controls only the source it asserts about.
func analyzeEntry(t *testing.T, files map[string]string, entry config.TestDouble) (Model, []Diagnostic) {
	t.Helper()
	return Analyze(buildProject(t, files), entry)
}

// entryFor returns the usual entry for a source in src/ with an output in doubles/.
func entryFor(source string) config.TestDouble {
	return config.TestDouble{
		Source:    "src/" + source,
		Output:    "doubles/" + source[:len(source)-len(".gd")] + "_double.gd",
		ClassName: "",
	}
}

// messagesOf returns the messages of diagnostics, for compact assertions.
func messagesOf(diagnostics []Diagnostic) []string {
	messages := make([]string, 0, len(diagnostics))
	for _, diagnostic := range diagnostics {
		messages = append(messages, diagnostic.Message)
	}
	return messages
}

// readRepositoryFile reads a repository-relative slash path from the module root.
func readRepositoryFile(t *testing.T, relative string) string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join("..", "..", filepath.FromSlash(relative)))
	require.NoError(t, err)
	return string(data)
}
