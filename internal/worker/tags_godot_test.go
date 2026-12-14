package worker_test

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"

	"github.com/cafecito-games/gdtest/internal/discovery"
	"github.com/cafecito-games/gdtest/internal/executor"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/worker"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestGodotTagsInheritAcrossSuitesRowsAndHooksWithoutSiblingLeakage(t *testing.T) {
	if _, err := exec.LookPath("godot"); err != nil {
		t.Skip("Godot tag test skipped: godot is not on PATH")
	}
	root := copyGodotProject(t, repositoryRoot(t))
	taggedSource := `# @tags: smoke, unit
extends GDTest

var _observed_suites: Dictionary[String, Array] = {}
var _observed_cases: Dictionary[String, Array] = {}

func before_suite(suite: GDTestSuiteInfo) -> void:
	var tags: Array[String] = suite.tags
	_observed_suites[suite.name] = tags.duplicate()
	# Mutate the returned copy to confirm defensive copying.
	tags.append("mutated")

func before_case(case_info: GDTestCaseInfo) -> void:
	var tags: Array[String] = case_info.tags
	_observed_cases[case_info.name] = tags.duplicate()
	tags.append("mutated")

func suite() -> void:
	define("outer", func() -> void:
		define("inner", func() -> void:
			test("nested leaf", func() -> void:
				expect_equal(_observed_suites["outer"], ["smoke", "unit", "combat"])
				expect_equal(_observed_suites["inner"], ["smoke", "unit", "combat", "melee"])
				expect_equal(_observed_cases["nested leaf"], ["smoke", "unit", "combat", "melee", "critical"])
			, false, 0.0, ["critical", "smoke"])
			test_each("named rows", {"alpha": [1], "beta": [2]}, func(value: int) -> void:
				expect_equal(value, value)
			, false, 0.0, ["table/named"])
			test_each_only("focused rows", [[10], [20]], func(value: int) -> void:
				expect_equal(value, value)
			, 0.0, ["table/focused"])
		, false, 0.0, ["melee", "unit"])
		test("outer sibling", func() -> void:
			expect_equal(_observed_cases["outer sibling"], ["smoke", "unit", "combat"])
		)
	, false, 0.0, ["combat"])
	define_only("focused sibling", func() -> void:
		test_only("focused sibling case", func() -> void:
			expect_equal(_observed_suites["focused sibling"], ["smoke", "unit", "focused-group"])
			expect_equal(_observed_cases["focused sibling case"], ["smoke", "unit", "focused-group", "focused-leaf"])
		, 0.0, ["focused-leaf"])
	, 0.0, ["focused-group"])
	test("root sibling", func() -> void:
		expect_equal(_observed_cases["root sibling"], ["smoke", "unit"])
	)

# @tags: method-tag
func test_method_rows(value: int) -> void:
	expect_equal(value, value)

func test_method_rows__cases() -> Dictionary[String, Variant]:
	return {"first": [1], "second": [2]}

func test_method_plain() -> void:
	expect_equal(_observed_cases["Method plain"], ["smoke", "unit"])
`
	untaggedSource := `extends GDTest

func suite() -> void:
	define("plain group", func() -> void:
		test("plain dynamic", func() -> void:
			expect_true(true)
		)
	)

func test_plain_method() -> void:
	expect_true(true)
`
	taggedPath := filepath.Join(root, "tests", "tagged.test.gd")
	untaggedPath := filepath.Join(root, "tests", "untagged.test.gd")
	require.NoError(t, os.MkdirAll(filepath.Dir(taggedPath), 0o700))
	require.NoError(t, os.WriteFile(taggedPath, []byte(taggedSource), 0o600))
	require.NoError(t, os.WriteFile(untaggedPath, []byte(untaggedSource), 0o600))

	taggedPlan, err := discovery.Parse("tests/tagged.test.gd", []byte(taggedSource))
	require.NoError(t, err)
	untaggedPlan, err := discovery.Parse("tests/untagged.test.gd", []byte(untaggedSource))
	require.NoError(t, err)

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	process, err := worker.Start(ctx, worker.ProcessOptions{
		Godot: "godot", Project: root, SessionID: "worker-tags", Generation: 1,
	})
	require.NoError(t, err)
	defer shutdown(t, process)

	plan := model.TestPlan{
		ProtocolVersion:    model.ProtocolVersion,
		RunID:              "discover-tags",
		Generation:         1,
		ContentFingerprint: "tags-content",
		OnlyMode:           "ignore",
		Files:              []model.FilePlan{taggedPlan, untaggedPlan},
	}
	manifest, err := process.Discover(ctx, plan)
	require.NoError(t, err)
	require.Empty(t, manifest.Errors)
	require.Len(t, manifest.Files, 2)

	taggedFile := manifest.Files[0]
	assert.Equal(t, []string{"smoke", "unit"}, taggedFile.Tags)
	casesByName := make(map[string]model.DiscoveryCase, len(taggedFile.Cases))
	for _, testCase := range taggedFile.Cases {
		casesByName[testCase.Name] = testCase
	}

	leaf := casesByName["nested leaf"]
	assert.Equal(t, []string{"smoke", "unit", "combat", "melee", "critical"}, leaf.Tags)
	require.Len(t, leaf.Suites, 2)
	assert.Equal(t, []string{"smoke", "unit", "combat"}, leaf.Suites[0].Tags)
	assert.Equal(t, []string{"smoke", "unit", "combat", "melee"}, leaf.Suites[1].Tags)

	// Every test_each row inherits file + outer + inner + test_each tags.
	assert.Equal(t, []string{"smoke", "unit", "combat", "melee", "table/named"}, casesByName["named rows [alpha]"].Tags)
	assert.Equal(t, []string{"smoke", "unit", "combat", "melee", "table/named"}, casesByName["named rows [beta]"].Tags)
	assert.Equal(t, []string{"smoke", "unit", "combat", "melee", "table/focused"}, casesByName["focused rows 1: [10]"].Tags)
	assert.Equal(t, []string{"smoke", "unit", "combat", "melee", "table/focused"}, casesByName["focused rows 2: [20]"].Tags)

	// Sibling cases and sibling suites must never inherit inner or peer tags.
	assert.Equal(t, []string{"smoke", "unit", "combat"}, casesByName["outer sibling"].Tags)
	assert.Equal(t, []string{"smoke", "unit", "focused-group", "focused-leaf"}, casesByName["focused sibling case"].Tags)
	assert.Equal(t, []string{"smoke", "unit"}, casesByName["root sibling"].Tags)

	// Static parameterized rows inherit file + method tags.
	assert.Equal(t, []string{"smoke", "unit", "method-tag"}, casesByName["Method rows [first]"].Tags)
	assert.Equal(t, []string{"smoke", "unit", "method-tag"}, casesByName["Method rows [second]"].Tags)
	assert.Equal(t, []string{"smoke", "unit"}, casesByName["Method plain"].Tags)

	// Untagged files, suites, and cases omit tags cleanly.
	untaggedFile := manifest.Files[1]
	assert.Empty(t, untaggedFile.Tags)
	for _, testCase := range untaggedFile.Cases {
		assert.Empty(t, testCase.Tags)
		for _, suite := range testCase.Suites {
			assert.Empty(t, suite.Tags)
		}
	}

	// Execute all cases with only_mode=ignore so hook assertions run in Godot.
	require.NoError(t, process.Reset(ctx))
	plan.RunID = "run-tags"
	var runFinished model.Event
	failures := make([]model.Event, 0)
	err = process.Run(ctx, plan, executor.EventSinkFunc(func(event model.Event) error {
		switch event.Type {
		case model.EventAssertionFail, model.EventWorkerError:
			failures = append(failures, event)
		case model.EventRunFinished:
			runFinished = event
		}
		return nil
	}))
	require.NoError(t, err)
	assert.Empty(t, failures)
	assert.Equal(t, "pass", runFinished.Status)
}

func TestGodotDynamicInvalidTagsReportSourceLocatedDiscoveryErrors(t *testing.T) {
	if _, err := exec.LookPath("godot"); err != nil {
		t.Skip("Godot dynamic invalid-tag test skipped: godot is not on PATH")
	}
	root := copyGodotProject(t, repositoryRoot(t))
	source := `extends GDTest

func suite() -> void:
	define("bad suite", func() -> void:
		test("bad case", func() -> void:
			expect_true(true)
		, false, 0.0, ["smoke", "smoke"])
	, false, 0.0, ["Uppercase"])
	test_each("multi row bad tag", [[1], [2], [3]], func(value: int) -> void:
		expect_equal(value, value)
	, false, 0.0, ["bad tag"])
	test_each("empty rows bad tag", [], func() -> void:
		expect_true(true)
	, false, 0.0, [""])
`
	path := filepath.Join(root, "tests", "invalid_dynamic_tags.test.gd")
	require.NoError(t, os.MkdirAll(filepath.Dir(path), 0o700))
	require.NoError(t, os.WriteFile(path, []byte(source), 0o600))
	filePlan, err := discovery.Parse("tests/invalid_dynamic_tags.test.gd", []byte(source))
	require.NoError(t, err)

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	process, err := worker.Start(ctx, worker.ProcessOptions{
		Godot: "godot", Project: root, SessionID: "worker-invalid-tags", Generation: 1,
	})
	require.NoError(t, err)
	defer shutdown(t, process)

	manifest, err := process.Discover(ctx, model.TestPlan{
		ProtocolVersion:    model.ProtocolVersion,
		RunID:              "discover-invalid-tags",
		Generation:         1,
		ContentFingerprint: "invalid-tags",
		Files:              []model.FilePlan{filePlan},
	})
	require.NoError(t, err)
	// Four distinct invalid registrations (multi-row test_each must report once, not 3 times).
	require.Len(t, manifest.Errors, 4)
	messages := make([]string, 0, len(manifest.Errors))
	for _, finding := range manifest.Errors {
		assert.Equal(t, "worker.discovery", finding.Code)
		require.NotNil(t, finding.Location)
		assert.Equal(t, "tests/invalid_dynamic_tags.test.gd", finding.Location.File)
		assert.Positive(t, finding.Location.Line)
		messages = append(messages, finding.Message)
	}
	assert.Contains(t, messages[0], "lowercase ASCII")
	assert.Contains(t, messages[1], "whitespace")
	assert.Contains(t, messages[2], "must not be empty")
	assert.Contains(t, messages[3], "duplicate tag")
}
