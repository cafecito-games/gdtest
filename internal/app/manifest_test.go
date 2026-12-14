package app

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/cafecito-games/gdtest/internal/discovery"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/selection"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestGodotIdentityDoesNotExecuteBinaryAndDescriptionDoes(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	executable := filepath.Join(root, "godot-test")
	marker := filepath.Join(root, "executed")
	script := "#!/bin/sh\nprintf executed > \"" + marker + "\"\nprintf '4.7.test\\n'\n"
	require.NoError(t, os.WriteFile(executable, []byte(script), 0o700))

	first, err := godotIdentity(executable)
	require.NoError(t, err)
	assert.NotEmpty(t, first)
	_, err = os.Stat(marker)
	require.ErrorIs(t, err, os.ErrNotExist)

	path, engineVersion, err := godotDescription(context.Background(), executable)
	require.NoError(t, err)
	canonicalExecutable, err := filepath.EvalSymlinks(executable)
	require.NoError(t, err)
	assert.Equal(t, filepath.ToSlash(canonicalExecutable), path)
	assert.Equal(t, "4.7.test", engineVersion)
	require.FileExists(t, marker)

	require.NoError(t, os.WriteFile(executable, []byte(script+"# changed\n"), 0o700))
	second, err := godotIdentity(executable)
	require.NoError(t, err)
	assert.NotEqual(t, first, second)
}

func TestDiscoveryCandidatesResolveDynamicStableIDToOwningFile(t *testing.T) {
	t.Parallel()
	manifest := discovery.Manifest{Files: []model.FilePlan{
		{Path: "tests/alpha.test.gd", Cases: []model.CasePlan{{ID: "tests/alpha.test.gd::test_static"}}},
		{Path: "tests/beta.test.gd", Cases: []model.CasePlan{{ID: "tests/beta.test.gd::test_static"}}},
	}}

	selected, err := discoveryCandidates(
		manifest,
		nil, "",
		selection.Layer{
			Selectors: []string{"tests/alpha.test.gd::dynamic@12:0[nested/case]"},
			TagMatch:  "any",
		},
		false,
	)
	require.NoError(t, err)
	require.Len(t, selected.manifest.Files, 1)
	assert.Equal(t, "tests/alpha.test.gd", selected.manifest.Files[0].Path)
}

func TestDiscoveryCandidatesRetainDynamicOnlyOwnerFile(t *testing.T) {
	t.Parallel()
	manifest := discovery.Manifest{Files: []model.FilePlan{
		{Path: "tests/dynamic_only.test.gd"},
		{Path: "tests/static.test.gd", Cases: []model.CasePlan{{ID: "tests/static.test.gd::test_static"}}},
	}}

	selected, err := discoveryCandidates(
		manifest,
		nil, "",
		selection.Layer{
			Selectors: []string{"tests/dynamic_only.test.gd::dynamic@3:0[generated]"},
			TagMatch:  "any",
		},
		false,
	)

	require.NoError(t, err)
	require.Len(t, selected.manifest.Files, 1)
	assert.Equal(t, "tests/dynamic_only.test.gd", selected.manifest.Files[0].Path)
	assert.Empty(t, selected.manifest.Files[0].Cases)
}

func TestDiscoveryCandidatesSuiteAndSuiteIDNarrowing(t *testing.T) {
	t.Parallel()
	manifest := discovery.Manifest{Files: []model.FilePlan{
		{Path: "tests/items/alpha.test.gd", Cases: []model.CasePlan{{ID: "tests/items/alpha.test.gd::test_a"}}},
		{Path: "tests/items/beta.test.gd", Cases: []model.CasePlan{{ID: "tests/items/beta.test.gd::test_b"}}},
		{Path: "tests/items_old/alpha.test.gd", Cases: []model.CasePlan{{ID: "tests/items_old/alpha.test.gd::test_old"}}},
	}}

	// Machine suite-id narrows candidate files directly to the named file.
	narrowed, err := discoveryCandidates(
		manifest, nil, "", selection.Layer{SuiteIDs: []string{"tests/items/beta.test.gd::Weapons@0"}, TagMatch: "any"}, false,
	)
	require.NoError(t, err)
	require.Len(t, narrowed.manifest.Files, 1)
	assert.Equal(t, "tests/items/beta.test.gd", narrowed.manifest.Files[0].Path)

	// Display-path --suite preserves positional directory scope without crossing directory boundaries.
	scoped, err := discoveryCandidates(
		manifest, nil, "", selection.Layer{Selectors: []string{"tests/items/"}, Suites: []string{"Alpha"}, TagMatch: "any"}, false,
	)
	require.NoError(t, err)
	require.Len(t, scoped.manifest.Files, 2)
	assert.Equal(t, "tests/items/alpha.test.gd", scoped.manifest.Files[0].Path)
	assert.Equal(t, "tests/items/beta.test.gd", scoped.manifest.Files[1].Path)

	// Unknown suite-id fails closed unless allow-empty is set.
	_, err = discoveryCandidates(
		manifest, nil, "", selection.Layer{Selectors: []string{"tests/items/"}, SuiteIDs: []string{"tests/items_old/alpha.test.gd"}, TagMatch: "any"}, false,
	)
	require.ErrorContains(t, err, "unknown suite-id selector(s): tests/items_old/alpha.test.gd")

	allowed, err := discoveryCandidates(
		manifest, nil, "", selection.Layer{Selectors: []string{"tests/items/"}, SuiteIDs: []string{"tests/items_old/alpha.test.gd"}, TagMatch: "any"}, true,
	)
	require.NoError(t, err)
	assert.Empty(t, allowed.manifest.Files)

	// Malformed display path fails closed before discovery.
	_, err = discoveryCandidates(manifest, nil, "", selection.Layer{Suites: []string{"Alpha::"}, TagMatch: "any"}, true)
	require.ErrorContains(t, err, "empty suite segment")

	// Malformed tags and tag-match modes fail closed before discovery.
	_, err = discoveryCandidates(manifest, nil, "", selection.Layer{Tags: []string{"BadUpper"}, TagMatch: "any"}, true)
	require.ErrorContains(t, err, "invalid --tag value")

	_, err = discoveryCandidates(manifest, nil, "", selection.Layer{ExcludeTags: []string{"-slow"}, TagMatch: "any"}, true)
	require.ErrorContains(t, err, "invalid --exclude-tag value")

	_, err = discoveryCandidates(manifest, nil, "", selection.Layer{Tags: []string{"smoke"}, TagMatch: "bogus"}, true)
	require.ErrorContains(t, err, "invalid tag match mode")
}

func TestSelectCompletedManifestSupportsDynamicIDsNamesAndAffectedIntersection(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	require.NoError(t, os.WriteFile(
		filepath.Join(root, "project.godot"),
		[]byte("config_version=5\n\n[application]\nconfig/name=\"selection\"\n"),
		0o600,
	))
	static := discovery.Manifest{
		Files: []model.FilePlan{
			{Path: "tests/alpha.test.gd", Cases: []model.CasePlan{{ID: "tests/alpha.test.gd::test_static"}}},
			{Path: "tests/beta.test.gd", Cases: []model.CasePlan{{ID: "tests/beta.test.gd::test_static"}}},
		},
		Scripts: []discovery.ScriptMetadata{
			{Path: "tests/alpha.test.gd", Dependencies: []string{"src/value.gd"}},
			{Path: "tests/beta.test.gd"},
			{Path: "src/value.gd"},
		},
	}
	dynamicID := "tests/alpha.test.gd::dynamic@12:0[nested/generated%20case]"
	manifest := model.DiscoveryManifest{
		ProtocolVersion: model.ProtocolVersion,
		Generation:      2,
		Files: []model.DiscoveryFile{
			{Path: "tests/alpha.test.gd", Name: "Alpha", Cases: []model.DiscoveryCase{
				{
					ID:     dynamicID,
					Name:   "generated case",
					File:   "tests/alpha.test.gd",
					Line:   12,
					IsOnly: true,
					Suites: []model.DiscoverySuite{{ID: "nested@0", Name: "nested"}},
				},
				{ID: "tests/alpha.test.gd::test_static", Name: "static", File: "tests/alpha.test.gd", Line: 4},
			}},
			{Path: "tests/beta.test.gd", Name: "Beta", Cases: []model.DiscoveryCase{
				{ID: "tests/beta.test.gd::test_static", Name: "static", File: "tests/beta.test.gd", Line: 4},
			}},
		},
	}

	selected, err := selectCompletedManifest(manifest, static, root, selectionOptions{
		name:        "generated",
		affectedSet: true,
		affected:    []string{"src/value.gd"},
	})
	require.NoError(t, err)
	assert.Equal(t, []string{dynamicID}, selected.ids)
	require.NotEmpty(t, selected.reasons)
	assert.Equal(t, "tests/alpha.test.gd", selected.reasons[0].File)

	exact, err := selectCompletedManifest(manifest, static, root, selectionOptions{
		selectors: []string{dynamicID},
	})
	require.NoError(t, err)
	assert.Equal(t, []string{dynamicID}, exact.ids)

	// Valid unaffected suite intersected with affected succeeds as an empty affected set.
	unaffectedSuite, err := selectCompletedManifest(manifest, static, root, selectionOptions{
		suites:      []string{"Beta"},
		affectedSet: true,
		affected:    []string{"src/value.gd"},
	})
	require.NoError(t, err)
	assert.Empty(t, unaffectedSuite.ids)
	assert.Equal(t, "no tests were affected", unaffectedSuite.message)

	// Focus policy applies cleanly when enabled.
	focused, err := selectCompletedManifest(manifest, static, root, selectionOptions{
		suites:     []string{"Alpha"},
		onlyMode:   "auto",
		applyFocus: true,
	})
	require.NoError(t, err)
	assert.Equal(t, []string{dynamicID}, focused.ids)
	assert.Empty(t, focused.policyError)
}

func TestAffectedCandidatesReturnsExactEmptyMessageWithoutStartingGodot(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte("[application]\n"), 0o600))
	manifest := discovery.Manifest{
		Files:   []model.FilePlan{{Path: "tests/alpha.test.gd", Cases: []model.CasePlan{{ID: "tests/alpha.test.gd::test_a"}}}},
		Scripts: []discovery.ScriptMetadata{{Path: "tests/alpha.test.gd"}},
	}

	result, err := affectedCandidates(manifest, root, []string{"README.md"})
	require.NoError(t, err)
	assert.Empty(t, result.Manifest.Files)
	assert.Equal(t, "no tests were affected", result.Message)
}

func TestDiscoveryCandidatesAndSelectCompletedProfileNarrowing(t *testing.T) {
	t.Parallel()

	staticManifest := discovery.Manifest{Files: []model.FilePlan{
		{Path: "tests/items/inventory.test.gd", Cases: []model.CasePlan{{ID: "tests/items/inventory.test.gd::test_root"}}},
		{Path: "tests/items/dynamic_only.test.gd"},
		{Path: "tests/items/shared.test.gd"},
		{Path: "tests/items_old/legacy.test.gd", Cases: []model.CasePlan{{ID: "tests/items_old/legacy.test.gd::test_legacy"}}},
		{Path: "tests/items_old/shared.test.gd", Cases: []model.CasePlan{{ID: "tests/items_old/shared.test.gd::test_old_shared"}}},
	}}

	allCompletedFiles := map[string]model.DiscoveryFile{
		"tests/items/inventory.test.gd": {
			Path: "tests/items/inventory.test.gd",
			Name: "Inventory",
			Cases: []model.DiscoveryCase{
				{
					ID:   "tests/items/inventory.test.gd::dynamic@1:0[Weapons/sword]",
					Name: "sword",
					File: "tests/items/inventory.test.gd",
					Tags: []string{"smoke", "combat"},
					Suites: []model.DiscoverySuite{
						{ID: "Weapons@0", Name: "Weapons", Tags: []string{"combat"}},
					},
				},
				{
					ID:         "tests/items/inventory.test.gd::test_root",
					Name:       "test_root",
					MethodName: "test_root",
					File:       "tests/items/inventory.test.gd",
					Tags:       []string{"smoke"},
				},
			},
		},
		"tests/items/dynamic_only.test.gd": {
			Path: "tests/items/dynamic_only.test.gd",
			Name: "DynamicOnly",
			Cases: []model.DiscoveryCase{
				{
					ID:   "tests/items/dynamic_only.test.gd::dynamic@1:0[Generated/fast]",
					Name: "fast",
					File: "tests/items/dynamic_only.test.gd",
					Tags: []string{"smoke"},
					Suites: []model.DiscoverySuite{
						{ID: "Generated@0", Name: "Generated"},
					},
				},
			},
		},
		"tests/items/shared.test.gd": {
			Path: "tests/items/shared.test.gd",
			Name: "Shared",
			Cases: []model.DiscoveryCase{
				{
					ID:   "tests/items/shared.test.gd::dynamic@1:0[case]",
					Name: "case",
					File: "tests/items/shared.test.gd",
				},
			},
		},
		"tests/items_old/legacy.test.gd": {
			Path: "tests/items_old/legacy.test.gd",
			Name: "Legacy",
			Cases: []model.DiscoveryCase{
				{
					ID:         "tests/items_old/legacy.test.gd::test_legacy",
					Name:       "test_legacy",
					MethodName: "test_legacy",
					File:       "tests/items_old/legacy.test.gd",
					Tags:       []string{"smoke"},
				},
			},
		},
		"tests/items_old/shared.test.gd": {
			Path: "tests/items_old/shared.test.gd",
			Name: "Shared",
			Cases: []model.DiscoveryCase{
				{
					ID:         "tests/items_old/shared.test.gd::test_old_shared",
					Name:       "test_old_shared",
					MethodName: "test_old_shared",
					File:       "tests/items_old/shared.test.gd",
				},
			},
		},
	}

	completeFromCandidates := func(candidateManifest discovery.Manifest) model.DiscoveryManifest {
		files := make([]model.DiscoveryFile, 0, len(candidateManifest.Files))
		for _, file := range candidateManifest.Files {
			files = append(files, allCompletedFiles[file.Path])
		}
		return model.DiscoveryManifest{
			ProtocolVersion: model.ProtocolVersion,
			Generation:      1,
			Files:           files,
		}
	}

	runPipeline := func(
		profile *selection.Layer,
		profileName string,
		cli selection.Layer,
		allowEmpty bool,
	) (discoveryCandidateResult, completedSelection, error) {
		candidates, err := discoveryCandidates(staticManifest, profile, profileName, cli, allowEmpty)
		if err != nil {
			return candidates, completedSelection{}, err
		}
		completed := completeFromCandidates(candidates.manifest)
		selected, err := selectCompletedManifest(completed, staticManifest, "", selectionOptions{
			profile:     candidates.effectiveProfileLayer,
			profileName: profileName,
			selectors:   candidates.effectiveCLILayer.Selectors,
			suites:      candidates.effectiveCLILayer.Suites,
			suiteIDs:    candidates.effectiveCLILayer.SuiteIDs,
			name:        candidates.effectiveCLILayer.Name,
			tags:        candidates.effectiveCLILayer.Tags,
			excludeTags: candidates.effectiveCLILayer.ExcludeTags,
			tagMatch:    candidates.effectiveCLILayer.TagMatch,
			allowEmpty:  allowEmpty,
		})
		return candidates, selected, err
	}

	t.Run("narrowing multi-selector profile prunes profile layer and succeeds", func(t *testing.T) {
		t.Parallel()
		profile := &selection.Layer{
			Selectors: []string{"tests/items/", "tests/items_old/"},
			TagMatch:  "any",
		}
		candidates, selected, err := runPipeline(profile, "core", selection.Layer{
			Selectors: []string{"tests/items/"},
			TagMatch:  "any",
		}, false)
		require.NoError(t, err)
		require.NotNil(t, candidates.effectiveProfileLayer)
		assert.Equal(t, []string{"tests/items/"}, candidates.effectiveProfileLayer.Selectors)
		assert.Equal(t, []string{
			"tests/items/inventory.test.gd::dynamic@1:0[Weapons/sword]",
			"tests/items/inventory.test.gd::test_root",
			"tests/items/dynamic_only.test.gd::dynamic@1:0[Generated/fast]",
			"tests/items/shared.test.gd::dynamic@1:0[case]",
		}, selected.ids)
	})

	t.Run("narrowing multi-suite-id profile prunes profile suite IDs and succeeds", func(t *testing.T) {
		t.Parallel()
		profile := &selection.Layer{
			SuiteIDs: []string{
				"tests/items/inventory.test.gd::Weapons@0",
				"tests/items_old/legacy.test.gd",
			},
			TagMatch: "any",
		}
		candidates, selected, err := runPipeline(profile, "core-ids", selection.Layer{
			Selectors: []string{"tests/items/"},
			TagMatch:  "any",
		}, false)
		require.NoError(t, err)
		require.NotNil(t, candidates.effectiveProfileLayer)
		assert.Equal(t, []string{"tests/items/inventory.test.gd::Weapons@0"}, candidates.effectiveProfileLayer.SuiteIDs)
		assert.Equal(t, []string{
			"tests/items/inventory.test.gd::dynamic@1:0[Weapons/sword]",
		}, selected.ids)
	})

	t.Run("narrowing multi-suite profile retains discovery files and selects intersection", func(t *testing.T) {
		t.Parallel()
		profile := &selection.Layer{
			Suites:   []string{"Inventory::Weapons", "Legacy"},
			TagMatch: "any",
		}
		candidates, selected, err := runPipeline(profile, "gameplay", selection.Layer{
			Selectors: []string{"tests/items/"},
			TagMatch:  "any",
		}, false)
		require.NoError(t, err)
		require.NotNil(t, candidates.effectiveProfileLayer)
		assert.Equal(t, profile.Suites, candidates.effectiveProfileLayer.Suites)
		assert.Equal(t, []string{
			"tests/items/inventory.test.gd::dynamic@1:0[Weapons/sword]",
		}, selected.ids)
	})

	t.Run("narrowing directory profile with cross-file CLI suites and mixed suite plus suite-id succeeds", func(t *testing.T) {
		t.Parallel()
		profile := &selection.Layer{
			Selectors: []string{"tests/items/"},
			Tags:      []string{"smoke"},
			TagMatch:  "any",
		}
		_, selectedSuites, err := runPipeline(profile, "Quick checks", selection.Layer{
			Suites:   []string{"Inventory::Weapons", "Legacy"},
			TagMatch: "any",
		}, false)
		require.NoError(t, err)
		assert.Equal(t, []string{
			"tests/items/inventory.test.gd::dynamic@1:0[Weapons/sword]",
		}, selectedSuites.ids)

		_, selectedMixed, err := runPipeline(profile, "Quick checks", selection.Layer{
			Suites:   []string{"Inventory::Weapons"},
			SuiteIDs: []string{"tests/items_old/legacy.test.gd"},
			TagMatch: "any",
		}, false)
		require.NoError(t, err)
		assert.Equal(t, []string{
			"tests/items/inventory.test.gd::dynamic@1:0[Weapons/sword]",
		}, selectedMixed.ids)
	})

	t.Run("intersecting valid suite profile with disjoint CLI file reports empty intersection", func(t *testing.T) {
		t.Parallel()
		profile := &selection.Layer{
			Suites:   []string{"Inventory::Weapons"},
			TagMatch: "any",
		}
		_, _, err := runPipeline(profile, "combat", selection.Layer{
			Selectors: []string{"tests/items/dynamic_only.test.gd"},
			TagMatch:  "any",
		}, false)
		require.Error(t, err)
		assert.ErrorContains(t, err, `profile "combat" intersected with CLI selectors matched no tests`)
		assert.NotContains(t, err.Error(), "unknown suite")

		_, allowed, err := runPipeline(profile, "combat", selection.Layer{
			Selectors: []string{"tests/items/dynamic_only.test.gd"},
			TagMatch:  "any",
		}, true)
		require.NoError(t, err)
		assert.Empty(t, allowed.ids)
	})

	t.Run("directory-scoped profile suite does not become ambiguous when unioned with disjoint CLI directory", func(t *testing.T) {
		t.Parallel()
		profile := &selection.Layer{
			Selectors: []string{"tests/items/"},
			Suites:    []string{"Shared"},
			TagMatch:  "any",
		}
		_, _, err := runPipeline(profile, "items-shared", selection.Layer{
			Selectors: []string{"tests/items_old/"},
			TagMatch:  "any",
		}, false)
		require.Error(t, err)
		assert.ErrorContains(t, err, `profile "items-shared" intersected with CLI selectors matched no tests`)
		assert.NotContains(t, err.Error(), "ambiguous")

		_, allowed, err := runPipeline(profile, "items-shared", selection.Layer{
			Selectors: []string{"tests/items_old/"},
			TagMatch:  "any",
		}, true)
		require.NoError(t, err)
		assert.Empty(t, allowed.ids)
	})
}
