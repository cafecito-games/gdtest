package index

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"github.com/cafecito-games/gdtest/internal/cache"
	"github.com/cafecito-games/gdtest/internal/discovery"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestDiscoverUsesPathNeutralContentIdentity(t *testing.T) {
	t.Parallel()
	one := fixture(t)
	two := fixture(t)
	store, err := cache.Open(t.TempDir(), 1<<20)
	require.NoError(t, err)
	options := discovery.Options{Patterns: []string{"**/*.test.gd"}, Exclude: []string{".godot/**"}}
	first, err := discoverWithStore(context.Background(), one, options, store)
	require.NoError(t, err)
	second, err := discoverWithStore(context.Background(), two, options, store)
	require.NoError(t, err)
	assert.Equal(t, first, second)
	require.Len(t, first.Files, 1)
	require.Len(t, first.Files[0].Cases, 1)
	assert.Equal(t, "example.test.gd::test_value", first.Files[0].Cases[0].ID)
}

func TestDiscoverReusesParsedASTWhenAggregateConfigurationChanges(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	store, err := cache.Open(t.TempDir(), 1<<20)
	require.NoError(t, err)

	_, err = discoverWithStore(context.Background(), root, discovery.Options{
		Patterns: []string{"**/*.test.gd"},
	}, store)
	require.NoError(t, err)
	assert.Equal(t, 2, cacheEntryCount(t, store.Root()), "one AST and one aggregate manifest")

	_, err = discoverWithStore(context.Background(), root, discovery.Options{
		Patterns: []string{"example.test.gd"},
	}, store)
	require.NoError(t, err)
	assert.Equal(t, 3, cacheEntryCount(t, store.Root()), "configuration miss must reuse the AST entry")
}

func TestDecodeManifestRejectsMalformedApplicationPayload(t *testing.T) {
	t.Parallel()
	for _, payload := range [][]byte{
		[]byte(`{"files":[]}`),
		[]byte(`{"files":[],"structural_fingerprint":"s","content_fingerprint":"c"}`),
		[]byte(`{"schema":"static-manifest-v1","manifest":{"files":[],"structural_fingerprint":"s","content_fingerprint":"c"}}`),
		[]byte(`{"schema":"static-manifest-v2","manifest":{"files":[],"structural_fingerprint":"s","content_fingerprint":"c"}} trailing`),
		[]byte(`{"schema":"static-manifest-v2","manifest":{"files":[],"structural_fingerprint":"s","content_fingerprint":"c","unknown":true}}`),
		[]byte(`{"schema":"static-manifest-v2","manifest":{"files":[{"path":"a.test.gd","tags":["BadTag"],"cases":[]}],"structural_fingerprint":"s","content_fingerprint":"c"}}`),
		[]byte(`{"schema":"static-manifest-v2","manifest":{"files":[{"path":"a.test.gd","cases":[{"id":"a.test.gd::test_x","name":"X","method_name":"test_x","line":2,"tags":["smoke","smoke"]}]}],"structural_fingerprint":"s","content_fingerprint":"c"}}`),
	} {
		_, err := decodeManifest(payload)
		require.Error(t, err, string(payload))
	}
}

func TestDiscoverRefreshesWarmCacheOnTagRenameAndCorruptTags(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	store, err := cache.Open(t.TempDir(), 1<<20)
	require.NoError(t, err)
	options := discovery.Options{Patterns: []string{"**/*.test.gd"}}

	testFile := filepath.Join(root, "example.test.gd")
	require.NoError(t, os.WriteFile(testFile, []byte("# @tags: smoke\nextends GDTest\n\n# @tags: fast\nfunc test_value() -> void:\n\tpass\n"), 0o600))
	first, err := discoverWithStore(context.Background(), root, options, store)
	require.NoError(t, err)
	require.Len(t, first.Files, 1)
	assert.Equal(t, []string{"smoke"}, first.Files[0].Tags)
	assert.Equal(t, []string{"smoke", "fast"}, first.Files[0].Cases[0].Tags)

	// Corrupt the cached manifest entry with an invalid uppercase tag and verify rediscovery recovers cleanly.
	manifests, err := store.Section(cache.ClassManifest)
	require.NoError(t, err)
	var entries []string
	require.NoError(t, filepath.WalkDir(filepath.Join(store.Root(), cache.ClassManifest), func(name string, entry os.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if !entry.IsDir() && filepath.Ext(name) == ".json" {
			entries = append(entries, name)
		}
		return nil
	}))
	require.Len(t, entries, 1)
	key := filepath.Base(entries[0])
	key = key[:len(key)-len(".json")]
	corrupt := cachedManifest{
		Schema: manifestSchemaVersion,
		Manifest: discovery.Manifest{
			Files: []model.FilePlan{{
				Path: "example.test.gd",
				Tags: []string{"CorruptUpper"},
			}},
			StructuralFingerprint: "s",
			ContentFingerprint:    "c",
		},
	}
	encodedCorrupt, err := json.Marshal(corrupt)
	require.NoError(t, err)
	require.NoError(t, manifests.Put(context.Background(), key, encodedCorrupt))

	recovered, err := discoverWithStore(context.Background(), root, options, store)
	require.NoError(t, err)
	assert.Equal(t, first.Files[0].Tags, recovered.Files[0].Tags)
	assert.Equal(t, first.Files[0].Cases[0].Tags, recovered.Files[0].Cases[0].Tags)

	// Rename only a tag and confirm warm discovery refreshes without changing IDs.
	require.NoError(t, os.WriteFile(testFile, []byte("# @tags: smoke\nextends GDTest\n\n# @tags: slow\nfunc test_value() -> void:\n\tpass\n"), 0o600))
	renamed, err := discoverWithStore(context.Background(), root, options, store)
	require.NoError(t, err)
	assert.Equal(t, first.Files[0].Cases[0].ID, renamed.Files[0].Cases[0].ID)
	assert.Equal(t, []string{"smoke", "slow"}, renamed.Files[0].Cases[0].Tags)
	assert.NotEqual(t, first.StructuralFingerprint, renamed.StructuralFingerprint)
	assert.NotEqual(t, first.ContentFingerprint, renamed.ContentFingerprint)
}

func TestDiscoverSeparatesManifestsFromParsedTrees(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	store, err := cache.Open(t.TempDir(), 1<<20)
	require.NoError(t, err)

	_, err = discoverWithStore(context.Background(), root, discovery.Options{
		Patterns: []string{"**/*.test.gd"},
	}, store)
	require.NoError(t, err)

	// An aggregate manifest is rewritten whenever any source changes and is
	// worthless once superseded, so it has to be retainable separately from
	// the parsed trees, which stay reusable across edits.
	assert.Equal(t, 1, cacheEntryCount(t, filepath.Join(store.Root(), cache.ClassAST)))
	assert.Equal(t, 1, cacheEntryCount(t, filepath.Join(store.Root(), cache.ClassManifest)))
}

func fixture(t *testing.T) string {
	t.Helper()
	root := t.TempDir()
	write := func(name, value string) {
		t.Helper()
		filename := filepath.Join(root, name)
		require.NoError(t, os.MkdirAll(filepath.Dir(filename), 0o755))
		require.NoError(t, os.WriteFile(filename, []byte(value), 0o600))
	}
	write("project.godot", "[application]\n")
	write("example.test.gd", "extends GDTest\nfunc test_value() -> void:\n\tpass\n")
	return root
}

func cacheEntryCount(t *testing.T, root string) int {
	t.Helper()
	count := 0
	err := filepath.WalkDir(root, func(name string, entry os.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if !entry.IsDir() && filepath.Ext(name) == ".json" {
			count++
		}
		return nil
	})
	require.NoError(t, err)
	return count
}
