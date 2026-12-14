package projectlayout

import (
	"io/fs"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestResolveRejectsUnusableLinkedRoots(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	sibling := t.TempDir()
	link(t, sibling, filepath.Join(root, "shared"))
	write(t, root, "regular.gd", "pass\n")
	write(t, root, "nested/inner.gd", "pass\n")

	for name, testCase := range map[string]struct {
		linkedRoots []string
		message     string
	}{
		"missing": {
			linkedRoots: []string{"absent"},
			message:     `linked_roots: resolve "absent"`,
		},
		"not a directory": {
			linkedRoots: []string{"regular.gd"},
			message:     "not a directory",
		},
		"nested inside another entry": {
			linkedRoots: []string{"shared", "shared/deeper"},
			message:     `is nested inside "shared"`,
		},
		"parent directory segment": {
			linkedRoots: []string{"../sibling"},
			message:     "must not contain a parent directory segment",
		},
		"project root": {
			linkedRoots: []string{"."},
			message:     "must not name the project root",
		},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			_, err := Resolve(root, testCase.linkedRoots)
			require.Error(t, err)
			assert.ErrorContains(t, err, testCase.message)
		})
	}
}

func TestResolveRejectsALinkThatContainsTheProjectRoot(t *testing.T) {
	t.Parallel()
	parent := t.TempDir()
	root := filepath.Join(parent, "project")
	require.NoError(t, os.Mkdir(root, 0o700))
	link(t, parent, filepath.Join(root, "everything"))

	_, err := Resolve(root, []string{"everything"})
	require.Error(t, err)
	assert.ErrorContains(t, err, "which contains the project root")
}

func TestResolveOrdersLinksByPrefix(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	first := t.TempDir()
	second := t.TempDir()
	link(t, second, filepath.Join(root, "second"))
	link(t, first, filepath.Join(root, "first"))

	layout, err := Resolve(root, []string{"second", "first"})
	require.NoError(t, err)
	require.Len(t, layout.Links, 2)
	assert.Equal(t, "first", layout.Links[0].Prefix)
	assert.Equal(t, "second", layout.Links[1].Prefix)
	assert.Equal(t, canonical(t, first), layout.Links[0].Target)
}

func TestWalkDescendsTrustedLinksAndReportsTheRest(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	trusted := t.TempDir()
	untrusted := t.TempDir()
	write(t, root, "local.gd", "pass\n")
	write(t, trusted, "linked.gd", "pass\n")
	write(t, trusted, "deeper/nested.gd", "pass\n")
	write(t, untrusted, "hidden.gd", "pass\n")
	link(t, trusted, filepath.Join(root, "shared"))
	link(t, untrusted, filepath.Join(root, "other"))
	link(t, filepath.Join(root, "local.gd"), filepath.Join(root, "alias.gd"))

	layout, err := Resolve(root, []string{"shared"})
	require.NoError(t, err)
	seen := walkEntries(t, layout)

	assert.Equal(t, map[string]string{
		"alias.gd":                "file",
		"local.gd":                "file",
		"other":                   "unfollowed",
		"shared":                  "dir",
		"shared/deeper":           "dir",
		"shared/deeper/nested.gd": "file",
		"shared/linked.gd":        "file",
	}, seen)
}

func TestWalkDoesNotFollowLinksInsideATrustedLink(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	trusted := t.TempDir()
	beyond := t.TempDir()
	write(t, beyond, "beyond.gd", "pass\n")
	link(t, beyond, filepath.Join(trusted, "beyond"))
	link(t, trusted, filepath.Join(root, "shared"))

	layout, err := Resolve(root, []string{"shared"})
	require.NoError(t, err)
	seen := walkEntries(t, layout)

	assert.Equal(t, "unfollowed", seen["shared/beyond"])
	assert.NotContains(t, seen, "shared/beyond/beyond.gd",
		"trust stops at the configured root; a link beneath it is reported, never followed")
}

func TestWalkSkipsADirectoryTheVisitorRefuses(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	trusted := t.TempDir()
	write(t, trusted, "linked.gd", "pass\n")
	write(t, root, "keep/kept.gd", "pass\n")
	write(t, root, "drop/dropped.gd", "pass\n")
	link(t, trusted, filepath.Join(root, "shared"))

	layout, err := Resolve(root, []string{"shared"})
	require.NoError(t, err)
	var paths []string
	require.NoError(t, layout.Walk(func(relative string, entry fs.DirEntry) error {
		if entry.IsDir() && (relative == "drop" || relative == "shared") {
			return fs.SkipDir
		}
		paths = append(paths, relative)
		return nil
	}))

	assert.ElementsMatch(t, []string{"keep", "keep/kept.gd"}, paths)
}

func TestWalkReportsADanglingLinkAsNeitherFileNorDirectory(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	link(t, filepath.Join(root, "absent"), filepath.Join(root, "dangling.gd"))

	layout, err := Resolve(root, nil)
	require.NoError(t, err)
	var entries []fs.DirEntry
	require.NoError(t, layout.Walk(func(_ string, entry fs.DirEntry) error {
		entries = append(entries, entry)
		return nil
	}))

	require.Len(t, entries, 1)
	assert.False(t, entries[0].Type().IsRegular())
	assert.False(t, entries[0].IsDir())
	assert.False(t, UnfollowedLink(entries[0]))
}

func TestWalkKeepsAFileLinkThatLeavesItsAuthorizedRootUnpromoted(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	trusted := t.TempDir()
	elsewhere := t.TempDir()
	write(t, elsewhere, "stray.gd", "pass\n")
	write(t, trusted, "linked.gd", "pass\n")
	link(t, trusted, filepath.Join(root, "shared"))
	link(t, filepath.Join(elsewhere, "stray.gd"), filepath.Join(root, "stray.gd"))
	link(t, filepath.Join(elsewhere, "stray.gd"), filepath.Join(trusted, "stray.gd"))

	layout, err := Resolve(root, []string{"shared"})
	require.NoError(t, err)
	seen := walkEntries(t, layout)

	assert.Equal(t, "file", seen["shared/linked.gd"])
	assert.Equal(t, "other", seen["stray.gd"],
		"a promoted entry is one a caller reads, so it must stay inside the root that authorizes it")
	assert.Equal(t, "other", seen["shared/stray.gd"],
		"a trusted link authorizes its own target, not whatever that target links on to")
}

func TestUnfollowedLinksReportsOnlyTheLinksAProjectCouldStillWant(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	trusted := t.TempDir()
	untrusted := t.TempDir()
	vendored := t.TempDir()
	nested := t.TempDir()
	link(t, nested, filepath.Join(trusted, "nested"))
	link(t, trusted, filepath.Join(root, "shared"))
	link(t, untrusted, filepath.Join(root, "other"))
	link(t, vendored, filepath.Join(root, "vendor"))
	write(t, root, "local.gd", "pass\n")

	layout, err := Resolve(root, []string{"shared"})
	require.NoError(t, err)
	links, err := layout.UnfollowedLinks([]string{"vendor/**"})
	require.NoError(t, err)

	assert.Equal(t, []string{"other", "shared/nested"}, links,
		"an excluded link is deliberate, a trusted one is followed, and a link beneath one is not")
}

func TestAllowsConfinesEachPathToItsOwnRoot(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	trusted := t.TempDir()
	elsewhere := t.TempDir()
	link(t, trusted, filepath.Join(root, "shared"))

	layout, err := Resolve(root, []string{"shared"})
	require.NoError(t, err)

	assert.True(t, layout.Allows("local.gd", filepath.Join(canonical(t, root), "local.gd")))
	assert.False(t, layout.Allows("local.gd", filepath.Join(canonical(t, elsewhere), "local.gd")))
	assert.True(t, layout.Allows("shared/linked.gd", filepath.Join(canonical(t, trusted), "linked.gd")))
	assert.False(t, layout.Allows("shared/linked.gd", filepath.Join(canonical(t, elsewhere), "linked.gd")),
		"a trusted link widens the project by exactly its own target")
	assert.False(t, layout.Allows("shared/linked.gd", filepath.Join(canonical(t, root), "linked.gd")))
}

func TestLoadReadsTrustedLinksFromProjectConfiguration(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	trusted := t.TempDir()
	link(t, trusted, filepath.Join(root, "shared"))
	write(t, root, "gdtest.json", `{"linked_roots":["shared"]}`)

	layout, err := Load(root)
	require.NoError(t, err)
	require.Len(t, layout.Links, 1)
	assert.Equal(t, "shared", layout.Links[0].Prefix)
	assert.Equal(t, canonical(t, trusted), layout.Links[0].Target)
}

func walkEntries(t *testing.T, layout Layout) map[string]string {
	t.Helper()
	seen := make(map[string]string)
	require.NoError(t, layout.Walk(func(relative string, entry fs.DirEntry) error {
		switch {
		case UnfollowedLink(entry):
			seen[relative] = "unfollowed"
		case entry.IsDir():
			seen[relative] = "dir"
		case entry.Type().IsRegular():
			seen[relative] = "file"
		default:
			seen[relative] = "other"
		}
		return nil
	}))
	return seen
}

func write(t *testing.T, root string, relative string, contents string) {
	t.Helper()
	name := filepath.Join(root, filepath.FromSlash(relative))
	require.NoError(t, os.MkdirAll(filepath.Dir(name), 0o700))
	require.NoError(t, os.WriteFile(name, []byte(contents), 0o600))
}

func link(t *testing.T, target string, name string) {
	t.Helper()
	require.NoError(t, os.MkdirAll(filepath.Dir(name), 0o700))
	if err := os.Symlink(target, name); err != nil {
		t.Skipf("symbolic links are unavailable: %v", err)
	}
}

func canonical(t *testing.T, name string) string {
	t.Helper()
	resolved, err := filepath.EvalSymlinks(name)
	require.NoError(t, err)
	return resolved
}
