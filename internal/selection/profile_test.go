package selection

import (
	"testing"

	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func profileFixtureManifest() model.DiscoveryManifest {
	return model.DiscoveryManifest{
		ProtocolVersion:    model.ProtocolVersion,
		Generation:         1,
		ContentFingerprint: "profile-fixture",
		Files: []model.DiscoveryFile{
			{
				Path: "tests/unit/math.test.gd",
				Name: "Math",
				Tags: []string{"unit", "smoke"},
				Cases: []model.DiscoveryCase{
					{
						ID:         "tests/unit/math.test.gd::test_add",
						File:       "tests/unit/math.test.gd",
						Name:       "test_add",
						MethodName: "test_add",
						Tags:       []string{"unit", "smoke", "fast"},
					},
					{
						ID:         "tests/unit/math.test.gd::test_add_slow",
						File:       "tests/unit/math.test.gd",
						Name:       "test_add_slow",
						MethodName: "test_add_slow",
						Tags:       []string{"unit", "smoke", "slow"},
					},
				},
			},
			{
				Path: "tests/combat/weapons.test.gd",
				Name: "Combat",
				Tags: []string{"combat"},
				Cases: []model.DiscoveryCase{
					{
						ID:   "tests/combat/weapons.test.gd::dynamic@1:0[sword crit]",
						File: "tests/combat/weapons.test.gd",
						Name: "sword crit",
						Tags: []string{"combat", "melee", "smoke"},
						Suites: []model.DiscoverySuite{
							{ID: "Melee@0", Name: "Melee", Tags: []string{"combat", "melee"}},
						},
					},
					{
						ID:     "tests/combat/weapons.test.gd::dynamic@2:0[axe slow]",
						File:   "tests/combat/weapons.test.gd",
						Name:   "axe slow",
						IsOnly: true,
						Tags:   []string{"combat", "melee", "slow"},
						Suites: []model.DiscoverySuite{
							{ID: "Melee@0", Name: "Melee", Tags: []string{"combat", "melee"}},
						},
					},
					{
						ID:   "tests/combat/weapons.test.gd::dynamic@3:0[bow]",
						File: "tests/combat/weapons.test.gd",
						Name: "bow",
						Tags: []string{"combat", "ranged"},
						Suites: []model.DiscoverySuite{
							{ID: "Ranged@0", Name: "Ranged", Tags: []string{"combat", "ranged"}},
						},
					},
				},
			},
		},
	}
}

func TestSelectCompletedProfileIntersectionCannotBroadenWithDirectories(t *testing.T) {
	t.Parallel()

	manifest := profileFixtureManifest()
	quickChecks := &Layer{
		Selectors:   []string{"tests/unit/"},
		Tags:        []string{"smoke"},
		ExcludeTags: []string{"slow"},
		TagMatch:    string(TagMatchAny),
	}

	// Profile alone returns only fast unit smoke test.
	base, err := SelectCompleted(manifest, CompletedOptions{
		Profile:     quickChecks,
		ProfileName: "Quick checks",
	})
	require.NoError(t, err)
	assert.Equal(t, []string{"tests/unit/math.test.gd::test_add"}, base.CaseIDs)

	// Adding a disjoint directory fails closed and never broadens.
	_, err = SelectCompleted(manifest, CompletedOptions{
		Profile:     quickChecks,
		ProfileName: "Quick checks",
		Selectors:   []string{"tests/combat/"},
	})
	var usage *UsageError
	require.ErrorAs(t, err, &usage)
	assert.ErrorContains(t, err, `profile "Quick checks" intersected with CLI selectors matched no tests`)

	// With --allow-empty, disjoint directory returns empty rather than broadening.
	emptyAllowed, err := SelectCompleted(manifest, CompletedOptions{
		Profile:     quickChecks,
		ProfileName: "Quick checks",
		Selectors:   []string{"tests/combat/"},
		AllowEmpty:  true,
	})
	require.NoError(t, err)
	assert.Empty(t, emptyAllowed.CaseIDs)

	// Adding a broader parent directory keeps only the profile's scope.
	broaderParent, err := SelectCompleted(manifest, CompletedOptions{
		Profile:     quickChecks,
		ProfileName: "Quick checks",
		Selectors:   []string{"tests/"},
	})
	require.NoError(t, err)
	assert.Equal(t, base.CaseIDs, broaderParent.CaseIDs)

	// Adding both unit and combat directories still intersects to unit only.
	multiDir, err := SelectCompleted(manifest, CompletedOptions{
		Profile:     quickChecks,
		ProfileName: "Quick checks",
		Selectors:   []string{"tests/unit/", "tests/combat/"},
	})
	require.NoError(t, err)
	assert.Equal(t, base.CaseIDs, multiDir.CaseIDs)
}

func TestSelectCompletedIntersectsTagsSuitesNameAffectedAndFocusAcrossLayers(t *testing.T) {
	t.Parallel()

	manifest := profileFixtureManifest()

	// Tag intersection: profile (combat OR unit, any) ∩ CLI (smoke, exclude slow).
	tagged, err := SelectCompleted(manifest, CompletedOptions{
		Profile: &Layer{
			Tags:     []string{"combat", "unit"},
			TagMatch: string(TagMatchAny),
		},
		ProfileName: "broad",
		Tags:        []string{"smoke"},
		ExcludeTags: []string{"slow"},
		TagMatch:    string(TagMatchAny),
	})
	require.NoError(t, err)
	assert.Equal(t, []string{
		"tests/unit/math.test.gd::test_add",
		"tests/combat/weapons.test.gd::dynamic@1:0[sword crit]",
	}, tagged.CaseIDs)

	// Exclusions from profile always win even if CLI includes the excluded tag.
	_, err = SelectCompleted(manifest, CompletedOptions{
		Profile: &Layer{
			ExcludeTags: []string{"slow"},
		},
		ProfileName: "fast-only",
		Tags:        []string{"slow"},
	})
	var usage *UsageError
	require.ErrorAs(t, err, &usage)
	assert.ErrorContains(t, err, `profile "fast-only" intersected with CLI selectors matched no tests`)

	// Suite narrowing: profile root suite Combat ∩ CLI nested suite Combat::Melee.
	narrowedSuite, err := SelectCompleted(manifest, CompletedOptions{
		Profile: &Layer{
			Suites:      []string{"Combat"},
			ExcludeTags: []string{"slow"},
		},
		ProfileName: "combat",
		Suites:      []string{"Combat::Melee"},
	})
	require.NoError(t, err)
	assert.Equal(t, []string{"tests/combat/weapons.test.gd::dynamic@1:0[sword crit]"}, narrowedSuite.CaseIDs)

	// Name intersection: profile substring "sword" ∩ CLI substring "crit".
	narrowedName, err := SelectCompleted(manifest, CompletedOptions{
		Profile: &Layer{
			Name: "sword",
		},
		ProfileName: "swords",
		Name:        "crit",
	})
	require.NoError(t, err)
	assert.Equal(t, []string{"tests/combat/weapons.test.gd::dynamic@1:0[sword crit]"}, narrowedName.CaseIDs)

	// Focus is evaluated over the profile-selected set: excluding slow removes focused axe slow,
	// so --only forbid passes.
	forbidOK, err := SelectCompleted(manifest, CompletedOptions{
		Profile: &Layer{
			Suites:      []string{"Combat::Melee"},
			ExcludeTags: []string{"slow"},
		},
		ProfileName: "combat",
		OnlyMode:    "forbid",
		ApplyFocus:  true,
	})
	require.NoError(t, err)
	assert.Empty(t, forbidOK.PolicyError)
	assert.False(t, forbidOK.HasFocus)
	assert.Equal(t, []string{"tests/combat/weapons.test.gd::dynamic@1:0[sword crit]"}, forbidOK.CaseIDs)

	// Empty profile ("Full verification") selects every case in manifest order.
	full, err := SelectCompleted(manifest, CompletedOptions{
		Profile:     &Layer{},
		ProfileName: "Full verification",
	})
	require.NoError(t, err)
	assert.Len(t, full.CaseIDs, 5)
}

func TestSelectCompletedFailsClosedOnDeletedProfileSuiteOrSelector(t *testing.T) {
	t.Parallel()

	manifest := profileFixtureManifest()

	// Deleted suite in profile fails closed even when CLI passes a valid selector.
	_, err := SelectCompleted(manifest, CompletedOptions{
		Profile: &Layer{
			Suites: []string{"Combat::Deleted"},
		},
		ProfileName: "stale-suite",
		Selectors:   []string{"tests/unit/"},
	})
	var usage *UsageError
	require.ErrorAs(t, err, &usage)
	assert.ErrorContains(t, err, `profile "stale-suite": unknown suite selector(s): Combat::Deleted`)

	// Deleted file in profile fails closed rather than silently dropping the profile.
	_, err = SelectCompleted(manifest, CompletedOptions{
		Profile: &Layer{
			Selectors: []string{"tests/deleted.test.gd"},
		},
		ProfileName: "stale-file",
	})
	require.ErrorAs(t, err, &usage)
	assert.ErrorContains(t, err, `profile "stale-file": unknown selector(s): tests/deleted.test.gd`)

	// With --allow-empty, deleted profile suite returns empty instead of widening to all tests.
	allowed, err := SelectCompleted(manifest, CompletedOptions{
		Profile: &Layer{
			Suites: []string{"Combat::Deleted"},
		},
		ProfileName: "stale-suite",
		AllowEmpty:  true,
	})
	require.NoError(t, err)
	assert.Empty(t, allowed.CaseIDs)
}

func TestSelectCompletedMultiSelectorMultiSuiteAndPerLayerSuiteScoping(t *testing.T) {
	t.Parallel()

	manifest := profileFixtureManifest()

	// Narrowing a multi-selector profile with a single CLI directory keeps only the intersection.
	multiSelector, err := SelectCompleted(manifest, CompletedOptions{
		Profile: &Layer{
			Selectors: []string{"tests/unit/", "tests/combat/"},
		},
		ProfileName: "core",
		Selectors:   []string{"tests/unit/"},
	})
	require.NoError(t, err)
	assert.Equal(t, []string{
		"tests/unit/math.test.gd::test_add",
		"tests/unit/math.test.gd::test_add_slow",
	}, multiSelector.CaseIDs)

	// Narrowing a multi-suite-id profile with a CLI directory keeps only matching suite IDs.
	multiSuiteID, err := SelectCompleted(manifest, CompletedOptions{
		Profile: &Layer{
			SuiteIDs: []string{
				"tests/unit/math.test.gd",
				"tests/combat/weapons.test.gd::Melee@0",
			},
		},
		ProfileName: "core-ids",
		Selectors:   []string{"tests/combat/"},
	})
	require.NoError(t, err)
	assert.Equal(t, []string{
		"tests/combat/weapons.test.gd::dynamic@1:0[sword crit]",
		"tests/combat/weapons.test.gd::dynamic@2:0[axe slow]",
	}, multiSuiteID.CaseIDs)

	// Narrowing a multi-suite display-path profile with a CLI directory resolves all profile suites cleanly.
	multiSuite, err := SelectCompleted(manifest, CompletedOptions{
		Profile: &Layer{
			Suites: []string{"Math", "Combat::Melee"},
		},
		ProfileName: "gameplay",
		Selectors:   []string{"tests/combat/"},
	})
	require.NoError(t, err)
	assert.Equal(t, []string{
		"tests/combat/weapons.test.gd::dynamic@1:0[sword crit]",
		"tests/combat/weapons.test.gd::dynamic@2:0[axe slow]",
	}, multiSuite.CaseIDs)

	// Narrowing a directory-scoped profile with multiple CLI --suite flags spanning files (and mixed --suite + --suite-id).
	crossFileSuites, err := SelectCompleted(manifest, CompletedOptions{
		Profile: &Layer{
			Selectors:   []string{"tests/combat/"},
			ExcludeTags: []string{"slow"},
		},
		ProfileName: "combat-dir",
		Suites:      []string{"Combat::Melee", "Math"},
	})
	require.NoError(t, err)
	assert.Equal(t, []string{
		"tests/combat/weapons.test.gd::dynamic@1:0[sword crit]",
	}, crossFileSuites.CaseIDs)

	mixedSuiteAndID, err := SelectCompleted(manifest, CompletedOptions{
		Profile: &Layer{
			Selectors:   []string{"tests/combat/"},
			ExcludeTags: []string{"slow"},
		},
		ProfileName: "combat-dir",
		Suites:      []string{"Combat::Melee"},
		SuiteIDs:    []string{"tests/unit/math.test.gd"},
	})
	require.NoError(t, err)
	assert.Equal(t, []string{
		"tests/combat/weapons.test.gd::dynamic@1:0[sword crit]",
	}, mixedSuiteAndID.CaseIDs)

	// Intersecting a valid single-suite profile with a disjoint CLI file reports empty intersection, not unknown suite.
	_, err = SelectCompleted(manifest, CompletedOptions{
		Profile: &Layer{
			Suites: []string{"Combat::Melee"},
		},
		ProfileName: "combat",
		Selectors:   []string{"tests/unit/math.test.gd"},
	})
	var usage *UsageError
	require.ErrorAs(t, err, &usage)
	assert.ErrorContains(t, err, `profile "combat" intersected with CLI selectors matched no tests`)
	assert.NotContains(t, err.Error(), "unknown suite")

	allowedDisjoint, err := SelectCompleted(manifest, CompletedOptions{
		Profile: &Layer{
			Suites: []string{"Combat::Melee"},
		},
		ProfileName: "combat",
		Selectors:   []string{"tests/unit/math.test.gd"},
		AllowEmpty:  true,
	})
	require.NoError(t, err)
	assert.Empty(t, allowedDisjoint.CaseIDs)

	// Per-layer positional selector scoping prevents false suite ambiguity across layers.
	sharedManifest := completedSuiteManifest()
	_, err = SelectCompleted(sharedManifest, CompletedOptions{
		Profile: &Layer{
			Selectors: []string{"tests/items/"},
			Suites:    []string{"Shared"},
		},
		ProfileName: "items-shared",
		Selectors:   []string{"tests/items_old/"},
	})
	require.ErrorAs(t, err, &usage)
	assert.ErrorContains(t, err, `profile "items-shared" intersected with CLI selectors matched no tests`)
	assert.NotContains(t, err.Error(), "ambiguous")

	allowedScopedShared, err := SelectCompleted(sharedManifest, CompletedOptions{
		Profile: &Layer{
			Selectors: []string{"tests/items/"},
			Suites:    []string{"Shared"},
		},
		ProfileName: "items-shared",
		Selectors:   []string{"tests/items_old/"},
		AllowEmpty:  true,
	})
	require.NoError(t, err)
	assert.Empty(t, allowedScopedShared.CaseIDs)

	sameDirShared, err := SelectCompleted(sharedManifest, CompletedOptions{
		Profile: &Layer{
			Selectors: []string{"tests/items/"},
			Suites:    []string{"Shared"},
		},
		ProfileName: "items-shared",
		Selectors:   []string{"tests/items/shared.test.gd"},
	})
	require.NoError(t, err)
	assert.Equal(t, []string{
		"tests/items/shared.test.gd::dynamic@5:0[Edge/first]",
		"tests/items/shared.test.gd::dynamic@9:0[Edge/second]",
	}, sameDirShared.CaseIDs)
}
