package selection

import (
	"testing"

	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestSuiteDisplayPathParseAndFormatRoundTrip(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name     string
		segments []string
		raw      string
	}{
		{
			name:     "root only",
			segments: []string{"Inventory"},
			raw:      "Inventory",
		},
		{
			name:     "default file path root with nested slash name",
			segments: []string{"tests/items/inventory.test.gd", "GET /items", "a/b"},
			raw:      "tests/items/inventory.test.gd::GET /items::a/b",
		},
		{
			name:     "commas and whitespace preserved verbatim",
			segments: []string{"Items, weapons, and armor", " edge case "},
			raw:      "Items, weapons, and armor:: edge case ",
		},
		{
			name:     "escaped colons and backslashes round-trip",
			segments: []string{"A:", ":B", "C::D", `E\F`, `G\:H`},
			raw:      `A\:::\:B::C\:\:D::E\\F::G\\\:H`,
		},
	}

	for _, testCase := range cases {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			formatted := FormatSuiteDisplayPath(testCase.segments)
			assert.Equal(t, testCase.raw, formatted)
			parsed, err := ParseSuiteDisplayPath(formatted)
			require.NoError(t, err)
			assert.Equal(t, testCase.segments, parsed)
		})
	}

	t.Run("unescaped single colon is accepted literally", func(t *testing.T) {
		t.Parallel()
		parsed, err := ParseSuiteDisplayPath("API::http://example.com")
		require.NoError(t, err)
		assert.Equal(t, []string{"API", "http://example.com"}, parsed)
	})
}

func TestSuiteDisplayPathRejectsMalformedSyntax(t *testing.T) {
	t.Parallel()

	invalid := []struct {
		raw  string
		want string
	}{
		{raw: "", want: "must not be empty"},
		{raw: "::", want: "empty suite segment"},
		{raw: "::Child", want: "empty suite segment"},
		{raw: "Root::", want: "empty suite segment"},
		{raw: "Root::::Child", want: "empty suite segment"},
		{raw: `Root\`, want: "trailing escape character"},
		{raw: `Root\nChild`, want: `unsupported escape sequence \n`},
		{raw: `Root\/Child`, want: `unsupported escape sequence \/`},
	}

	for _, testCase := range invalid {
		t.Run(testCase.raw, func(t *testing.T) {
			t.Parallel()
			_, err := ParseSuiteDisplayPath(testCase.raw)
			var usage *UsageError
			require.ErrorAs(t, err, &usage)
			assert.ErrorContains(t, err, testCase.want)
		})
	}
}

func TestParseSuiteIDValidatesAndNormalizes(t *testing.T) {
	t.Parallel()

	rootID, err := ParseSuiteID(`res://tests\items/inventory.test.gd`)
	require.NoError(t, err)
	assert.Equal(t, SuiteID{File: "tests/items/inventory.test.gd"}, rootID)
	assert.Equal(t, "tests/items/inventory.test.gd", rootID.String())

	nestedID, err := ParseSuiteID("tests/items/inventory.test.gd::Weapons@0/Swords@1")
	require.NoError(t, err)
	assert.Equal(t, SuiteID{
		File:     "tests/items/inventory.test.gd",
		NestedID: "Weapons@0/Swords@1",
	}, nestedID)
	assert.Equal(t, "tests/items/inventory.test.gd::Weapons@0/Swords@1", nestedID.String())

	for _, raw := range []string{
		"",
		"/abs/test.gd",
		`C:\abs\test.gd`,
		"../outside.test.gd",
		"tests/items/",
		"tests/**/*.test.gd",
		".",
		"tests/a.test.gd::",
		"::Weapons@0",
		"tests/a.test.gd::a::b",
	} {
		_, parseErr := ParseSuiteID(raw)
		var usage *UsageError
		require.ErrorAs(t, parseErr, &usage, raw)
	}
}

func TestSelectCompletedRootNestedOverlapAndDirectoryBoundary(t *testing.T) {
	t.Parallel()
	manifest := completedSuiteManifest()

	t.Run("root suite includes direct methods and all nested descendants", func(t *testing.T) {
		t.Parallel()
		result, err := SelectCompleted(manifest, CompletedOptions{
			Suites: []string{"Inventory"},
		})
		require.NoError(t, err)
		assert.Equal(t, []string{
			"tests/items/inventory.test.gd::dynamic@10:0[Weapons/sword]",
			"tests/items/inventory.test.gd::dynamic@12:0[Weapons/Melee/dagger]",
			"tests/items/inventory.test.gd::dynamic@20:0[Armor/shield]",
			"tests/items/inventory.test.gd::test_root_weight",
		}, result.CaseIDs)
	})

	t.Run("nested suite excludes siblings and direct parent cases", func(t *testing.T) {
		t.Parallel()
		result, err := SelectCompleted(manifest, CompletedOptions{
			Suites: []string{"Inventory::Weapons"},
		})
		require.NoError(t, err)
		assert.Equal(t, []string{
			"tests/items/inventory.test.gd::dynamic@10:0[Weapons/sword]",
			"tests/items/inventory.test.gd::dynamic@12:0[Weapons/Melee/dagger]",
		}, result.CaseIDs)
	})

	t.Run("deep nested suite excludes direct enclosing suite cases and siblings", func(t *testing.T) {
		t.Parallel()
		result, err := SelectCompleted(manifest, CompletedOptions{
			Suites: []string{"Inventory::Weapons::Melee"},
		})
		require.NoError(t, err)
		assert.Equal(t, []string{
			"tests/items/inventory.test.gd::dynamic@12:0[Weapons/Melee/dagger]",
		}, result.CaseIDs)
	})

	t.Run("directory boundary excludes sibling prefix directory", func(t *testing.T) {
		t.Parallel()
		result, err := SelectCompleted(manifest, CompletedOptions{
			Selectors: []string{"tests/items/"},
		})
		require.NoError(t, err)
		assert.Equal(t, []string{
			"tests/items/inventory.test.gd::dynamic@10:0[Weapons/sword]",
			"tests/items/inventory.test.gd::dynamic@12:0[Weapons/Melee/dagger]",
			"tests/items/inventory.test.gd::dynamic@20:0[Armor/shield]",
			"tests/items/inventory.test.gd::test_root_weight",
			"tests/items/shared.test.gd::dynamic@5:0[Edge/first]",
			"tests/items/shared.test.gd::dynamic@9:0[Edge/second]",
		}, result.CaseIDs)
	})

	t.Run("overlapping positional and suite selectors union in source order without duplicates", func(t *testing.T) {
		t.Parallel()
		result, err := SelectCompleted(manifest, CompletedOptions{
			Selectors: []string{
				"tests/items/",
				"tests/items/inventory.test.gd",
				"tests/items/inventory.test.gd::dynamic@12:0[Weapons/Melee/dagger]",
			},
			Suites: []string{"Inventory::Armor", "Inventory::Weapons::Melee"},
			SuiteIDs: []string{
				"tests/items/inventory.test.gd::Weapons@0",
				"tests/items/inventory.test.gd::Weapons@0/Melee@0",
			},
		})
		require.NoError(t, err)
		assert.Equal(t, []string{
			"tests/items/inventory.test.gd::dynamic@10:0[Weapons/sword]",
			"tests/items/inventory.test.gd::dynamic@12:0[Weapons/Melee/dagger]",
			"tests/items/inventory.test.gd::dynamic@20:0[Armor/shield]",
		}, result.CaseIDs)
	})

	t.Run("escaped colon display name distinguishes root from nested path", func(t *testing.T) {
		t.Parallel()
		colonManifest := model.DiscoveryManifest{
			ProtocolVersion: model.ProtocolVersion,
			Generation:      1,
			Files: []model.DiscoveryFile{
				{
					Path: "tests/literal.test.gd",
					Name: "Alpha::Beta",
					Cases: []model.DiscoveryCase{
						{ID: "tests/literal.test.gd::test_literal", Name: "Literal"},
					},
				},
				{
					Path: "tests/nested.test.gd",
					Name: "Alpha",
					Cases: []model.DiscoveryCase{
						{
							ID:   "tests/nested.test.gd::dynamic@4:0[Beta/case]",
							Name: "case",
							Suites: []model.DiscoverySuite{
								{ID: "Beta@0", Name: "Beta"},
							},
						},
					},
				},
			},
		}

		literal, err := SelectCompleted(colonManifest, CompletedOptions{
			Suites: []string{`Alpha\:\:Beta`},
		})
		require.NoError(t, err)
		assert.Equal(t, []string{"tests/literal.test.gd::test_literal"}, literal.CaseIDs)

		nested, err := SelectCompleted(colonManifest, CompletedOptions{
			Suites: []string{"Alpha::Beta"},
		})
		require.NoError(t, err)
		assert.Equal(t, []string{"tests/nested.test.gd::dynamic@4:0[Beta/case]"}, nested.CaseIDs)
	})
}

func TestSelectCompletedAmbiguityFailsClosedAndSuiteIDDisambiguates(t *testing.T) {
	t.Parallel()
	manifest := completedSuiteManifest()

	t.Run("duplicate root suite names across files fail closed even with allow-empty", func(t *testing.T) {
		t.Parallel()
		_, err := SelectCompleted(manifest, CompletedOptions{
			Suites:     []string{"Shared"},
			AllowEmpty: true,
		})
		var usage *UsageError
		require.ErrorAs(t, err, &usage)
		assert.ErrorContains(t, err, `ambiguous suite selector "Shared"`)
		assert.ErrorContains(t, err, "tests/items/shared.test.gd")
		assert.ErrorContains(t, err, "tests/items_old/shared.test.gd")
	})

	t.Run("duplicate sibling nested suites in one file fail closed and suite-id selects one", func(t *testing.T) {
		t.Parallel()
		singleFile := model.DiscoveryManifest{
			ProtocolVersion: manifest.ProtocolVersion,
			Generation:      manifest.Generation,
			Files:           []model.DiscoveryFile{manifest.Files[1]},
		}
		_, err := SelectCompleted(singleFile, CompletedOptions{
			Suites: []string{"Shared::Edge"},
		})
		var usage *UsageError
		require.ErrorAs(t, err, &usage)
		assert.ErrorContains(t, err, "tests/items/shared.test.gd::Edge@0")
		assert.ErrorContains(t, err, "tests/items/shared.test.gd::Edge@1")

		disambiguated, err := SelectCompleted(manifest, CompletedOptions{
			SuiteIDs: []string{"tests/items/shared.test.gd::Edge@1"},
		})
		require.NoError(t, err)
		assert.Equal(t, []string{"tests/items/shared.test.gd::dynamic@9:0[Edge/second]"}, disambiguated.CaseIDs)
	})

	t.Run("unknown suite and empty intersection fail closed unless allow-empty", func(t *testing.T) {
		t.Parallel()
		_, err := SelectCompleted(manifest, CompletedOptions{Suites: []string{"Missing"}})
		var usage *UsageError
		require.ErrorAs(t, err, &usage)
		assert.ErrorContains(t, err, "unknown suite selector(s): Missing")

		_, err = SelectCompleted(manifest, CompletedOptions{SuiteIDs: []string{"tests/items/inventory.test.gd::Missing@0"}})
		require.ErrorAs(t, err, &usage)
		assert.ErrorContains(t, err, "unknown suite-id selector(s)")

		_, err = SelectCompleted(manifest, CompletedOptions{
			Selectors: []string{"tests/items/inventory.test.gd::test_root_weight"},
			Suites:    []string{"Inventory::Weapons"},
		})
		require.ErrorAs(t, err, &usage)
		assert.ErrorContains(t, err, "matched no tests")

		allowed, err := SelectCompleted(manifest, CompletedOptions{
			Selectors:  []string{"tests/items/inventory.test.gd::test_root_weight"},
			Suites:     []string{"Inventory::Weapons"},
			AllowEmpty: true,
		})
		require.NoError(t, err)
		assert.Empty(t, allowed.CaseIDs)
	})
}

func TestSelectCompletedFocusAndAffectedIntersection(t *testing.T) {
	t.Parallel()
	manifest := completedSuiteManifest()

	t.Run("focus narrows within selected suite and policy errors mirror worker contract", func(t *testing.T) {
		t.Parallel()
		autoResult, err := SelectCompleted(manifest, CompletedOptions{
			Suites:     []string{"Inventory"},
			OnlyMode:   "auto",
			ApplyFocus: true,
		})
		require.NoError(t, err)
		assert.True(t, autoResult.HasFocus)
		assert.Empty(t, autoResult.PolicyError)
		assert.Equal(t, []string{"tests/items/inventory.test.gd::dynamic@12:0[Weapons/Melee/dagger]"}, autoResult.CaseIDs)

		ignoreResult, err := SelectCompleted(manifest, CompletedOptions{
			Suites:     []string{"Inventory"},
			OnlyMode:   "ignore",
			ApplyFocus: true,
		})
		require.NoError(t, err)
		assert.True(t, ignoreResult.HasFocus)
		assert.Len(t, ignoreResult.CaseIDs, 4)

		forbidResult, err := SelectCompleted(manifest, CompletedOptions{
			Suites:     []string{"Inventory"},
			OnlyMode:   "forbid",
			ApplyFocus: true,
		})
		require.NoError(t, err)
		assert.Equal(t, "focused tests are forbidden by only mode", forbidResult.PolicyError)

		// Focus in Weapons does not affect Armor when only Armor is selected.
		armorRequire, err := SelectCompleted(manifest, CompletedOptions{
			Suites:     []string{"Inventory::Armor"},
			OnlyMode:   "require",
			ApplyFocus: true,
		})
		require.NoError(t, err)
		assert.False(t, armorRequire.HasFocus)
		assert.Equal(t, "only mode requires at least one focused selected case", armorRequire.PolicyError)
	})

	t.Run("empty affected intersection succeeds even for valid suite and require mode", func(t *testing.T) {
		t.Parallel()
		result, err := SelectCompleted(manifest, CompletedOptions{
			Suites:       []string{"Inventory::Armor"},
			AllowedFiles: map[string]struct{}{"tests/items_old/shared.test.gd": {}},
			OnlyMode:     "require",
			ApplyFocus:   true,
		})
		require.NoError(t, err)
		assert.Empty(t, result.CaseIDs)
		assert.Empty(t, result.PolicyError)
	})
}

func completedSuiteManifest() model.DiscoveryManifest {
	return model.DiscoveryManifest{
		ProtocolVersion: model.ProtocolVersion,
		Generation:      2,
		Files: []model.DiscoveryFile{
			{
				Path: "tests/items/inventory.test.gd",
				Name: "Inventory",
				Line: 1,
				Cases: []model.DiscoveryCase{
					{
						ID:   "tests/items/inventory.test.gd::dynamic@10:0[Weapons/sword]",
						Name: "sword",
						File: "tests/items/inventory.test.gd",
						Suites: []model.DiscoverySuite{
							{ID: "Weapons@0", Name: "Weapons"},
						},
					},
					{
						ID:     "tests/items/inventory.test.gd::dynamic@12:0[Weapons/Melee/dagger]",
						Name:   "dagger",
						File:   "tests/items/inventory.test.gd",
						IsOnly: true,
						Suites: []model.DiscoverySuite{
							{ID: "Weapons@0", Name: "Weapons"},
							{ID: "Weapons@0/Melee@0", Name: "Melee", IsOnly: true},
						},
					},
					{
						ID:   "tests/items/inventory.test.gd::dynamic@20:0[Armor/shield]",
						Name: "shield",
						File: "tests/items/inventory.test.gd",
						Suites: []model.DiscoverySuite{
							{ID: "Armor@0", Name: "Armor"},
						},
					},
					{
						ID:         "tests/items/inventory.test.gd::test_root_weight",
						Name:       "Root weight",
						MethodName: "test_root_weight",
						File:       "tests/items/inventory.test.gd",
					},
				},
			},
			{
				Path: "tests/items/shared.test.gd",
				Name: "Shared",
				Line: 1,
				Cases: []model.DiscoveryCase{
					{
						ID:   "tests/items/shared.test.gd::dynamic@5:0[Edge/first]",
						Name: "first",
						File: "tests/items/shared.test.gd",
						Suites: []model.DiscoverySuite{
							{ID: "Edge@0", Name: "Edge"},
						},
					},
					{
						ID:   "tests/items/shared.test.gd::dynamic@9:0[Edge/second]",
						Name: "second",
						File: "tests/items/shared.test.gd",
						Suites: []model.DiscoverySuite{
							{ID: "Edge@1", Name: "Edge"},
						},
					},
				},
			},
			{
				Path: "tests/items_old/shared.test.gd",
				Name: "Shared",
				Line: 1,
				Cases: []model.DiscoveryCase{
					{
						ID:         "tests/items_old/shared.test.gd::test_legacy",
						Name:       "Legacy",
						MethodName: "test_legacy",
						File:       "tests/items_old/shared.test.gd",
					},
				},
			},
		},
	}
}
