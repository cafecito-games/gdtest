package config

import (
	"encoding/json"
	"fmt"
	"slices"
	"time"

	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/shard"
)

// CanonicalProjectKeys lists every legal top-level gdtest.json key in
// deterministic formatting and schema order.
var CanonicalProjectKeys = []string{
	"tests",
	"benchmarks",
	"exclude",
	"linked_roots",
	"godot",
	"jobs",
	"warm_workers",
	"worker_idle_timeout",
	"worker_max_runs",
	"case_timeout",
	"only_mode",
	"partition",
	"leak_check",
	"test_doubles",
	"profiles",
}

// CanonicalUserKeys lists every legal top-level user config.json key.
var CanonicalUserKeys = []string{
	"max_workers",
	"memory_budget_mb",
	"worker_max_age",
	"log_level",
	"godot",
	"cache_max_age",
	"cache_manifest_max_age",
	"cache_max_bytes",
}

// InvocationOverrides holds the explicit CLI flags from a run invocation that
// affect effective project configuration.
type InvocationOverrides struct {
	Godot        string
	Jobs         int
	JobsSet      bool
	OnlyMode     string
	Partition    string
	PartitionSet bool
}

// Inspection captures the resolved effective configuration, winning source per
// setting, raw project overrides, file state, and read-only user state.
type Inspection struct {
	File              ProjectFileSnapshot
	Effective         Project
	ConfigFingerprint string
	Sources           map[string]string
	RawOverrides      map[string]json.RawMessage
	User              UserSnapshot
	UserSources       map[string]string
	Profiles          []model.ProfileSummary
}

// ValidateInvocationOverrides checks explicit CLI override values before project access.
func ValidateInvocationOverrides(overrides InvocationOverrides) error {
	if overrides.JobsSet && overrides.Jobs < 0 {
		return &FieldError{Field: "jobs", Message: "jobs must be non-negative"}
	}
	if overrides.PartitionSet {
		if err := shard.ValidateMode(overrides.Partition); err != nil {
			return &FieldError{Field: "partition", Err: err}
		}
	}
	if overrides.OnlyMode != "" {
		if err := validateOnlyModeValue(overrides.OnlyMode); err != nil {
			return &FieldError{Field: "only_mode", Err: err}
		}
	}
	return nil
}

// ApplyInvocationOverrides applies run-invocation CLI overrides using the exact
// precedence rules used by `gdtest run`.
func ApplyInvocationOverrides(project *Project, overrides InvocationOverrides) error {
	if err := ValidateInvocationOverrides(overrides); err != nil {
		return err
	}
	if overrides.Godot != "" {
		project.Godot = overrides.Godot
	}
	if overrides.OnlyMode != "" {
		project.OnlyMode = overrides.OnlyMode
	}
	if overrides.PartitionSet {
		project.Partition = overrides.Partition
	}
	if overrides.JobsSet {
		project.Jobs = overrides.Jobs
	}
	if err := validateOnlyModeValue(project.OnlyMode); err != nil {
		return &FieldError{Field: "only_mode", Err: err}
	}
	if err := shard.ValidateMode(project.Partition); err != nil {
		return &FieldError{Field: "partition", Err: err}
	}
	return nil
}

func validateOnlyModeValue(value string) error {
	switch value {
	case "auto", "ignore", "require", "forbid":
		return nil
	default:
		return fmt.Errorf("only policy %q must be auto, ignore, require, or forbid", value)
	}
}

// InspectProject resolves the on-disk project configuration over user defaults
// and invocation overrides, recording winning provenance for every setting.
func InspectProject(root string, userSnapshot UserSnapshot, overrides InvocationOverrides) (Inspection, error) {
	if err := ValidateInvocationOverrides(overrides); err != nil {
		return Inspection{}, err
	}
	fileSnapshot, err := ReadProjectFile(root)
	if err != nil {
		return Inspection{}, err
	}
	return inspectSnapshot(fileSnapshot, userSnapshot, overrides)
}

// InspectCandidate validates and resolves untrusted candidate gdtest.json bytes
// over user defaults and invocation overrides without touching disk.
func InspectCandidate(data []byte, userSnapshot UserSnapshot, overrides InvocationOverrides) (Inspection, error) {
	if err := ValidateInvocationOverrides(overrides); err != nil {
		return Inspection{}, err
	}
	snapshot := ProjectFileSnapshot{
		Exists:   true,
		Data:     data,
		Revision: Revision(data),
		Mode:     0o644,
	}
	return inspectSnapshot(snapshot, userSnapshot, overrides)
}

func inspectSnapshot(fileSnapshot ProjectFileSnapshot, userSnapshot UserSnapshot, overrides InvocationOverrides) (Inspection, error) {
	defaults := Defaults()
	defaults.Godot = userSnapshot.User.Godot

	effective := defaults
	projectPresent := map[string]bool{}
	rawOverrides := map[string]json.RawMessage{}
	if fileSnapshot.Exists {
		decoded, err := DecodeProjectBytes(fileSnapshot.Data, defaults)
		if err != nil {
			return Inspection{}, err
		}
		effective = decoded.Project
		projectPresent = decoded.Present
		rawOverrides = decoded.RawFields
	}
	if err := ApplyInvocationOverrides(&effective, overrides); err != nil {
		return Inspection{}, err
	}
	fingerprint, err := effective.ConfigFingerprint()
	if err != nil {
		return Inspection{}, err
	}
	return Inspection{
		File:              fileSnapshot,
		Effective:         effective,
		ConfigFingerprint: fingerprint,
		Sources:           ComputeProjectSources(userSnapshot.Present, projectPresent, overrides),
		RawOverrides:      rawOverrides,
		User:              userSnapshot,
		UserSources:       ComputeUserSources(userSnapshot.Present),
		Profiles:          effective.ProfileSummaries(),
	}, nil
}

// ComputeProjectSources determines the winning source ("default", "user",
// "project", or "invocation") for every project setting, distinguishing absence
// from an explicit zero or default value.
func ComputeProjectSources(
	userPresent map[string]bool,
	projectPresent map[string]bool,
	overrides InvocationOverrides,
) map[string]string {
	sources := make(map[string]string, len(CanonicalProjectKeys)+2)
	for _, key := range CanonicalProjectKeys {
		sources[key] = model.ConfigSourceDefault
	}
	sources["leak_check.policy"] = model.ConfigSourceDefault
	sources["leak_check.ignore"] = model.ConfigSourceDefault

	if userPresent["godot"] {
		sources["godot"] = model.ConfigSourceUser
	}
	for _, key := range CanonicalProjectKeys {
		if projectPresent[key] {
			sources[key] = model.ConfigSourceProject
		}
	}
	if projectPresent["leak_check.policy"] {
		sources["leak_check.policy"] = model.ConfigSourceProject
	}
	if projectPresent["leak_check.ignore"] {
		sources["leak_check.ignore"] = model.ConfigSourceProject
	}
	if overrides.Godot != "" {
		sources["godot"] = model.ConfigSourceInvocation
	}
	if overrides.JobsSet {
		sources["jobs"] = model.ConfigSourceInvocation
	}
	if overrides.OnlyMode != "" {
		sources["only_mode"] = model.ConfigSourceInvocation
	}
	if overrides.PartitionSet {
		sources["partition"] = model.ConfigSourceInvocation
	}
	return sources
}

// ComputeUserSources determines whether each read-only user setting came from
// built-in defaults or ~/.config/gdtest/config.json.
func ComputeUserSources(userPresent map[string]bool) map[string]string {
	sources := make(map[string]string, len(CanonicalUserKeys))
	for _, key := range CanonicalUserKeys {
		if userPresent[key] {
			sources[key] = model.ConfigSourceUser
		} else {
			sources[key] = model.ConfigSourceDefault
		}
	}
	return sources
}

// ToModelEffectiveProject converts a resolved Project into the backend-neutral
// schema emitted by `gdtest config ... --json`.
func ToModelEffectiveProject(project Project) model.ConfigEffectiveProject {
	doubles := make([]model.ConfigTestDouble, len(project.TestDoubles))
	for index, entry := range project.TestDoubles {
		doubles[index] = model.ConfigTestDouble{
			Source:    entry.Source,
			Output:    entry.Output,
			ClassName: entry.ClassName,
		}
	}
	ignore := slices.Clone(project.LeakCheck.Ignore)
	if ignore == nil {
		ignore = []string{}
	}
	linkedRoots := slices.Clone(project.LinkedRoots)
	if linkedRoots == nil {
		linkedRoots = []string{}
	}
	return model.ConfigEffectiveProject{
		Tests:             slices.Clone(project.Tests),
		Benchmarks:        slices.Clone(project.Benchmarks),
		Exclude:           slices.Clone(project.Exclude),
		LinkedRoots:       linkedRoots,
		Godot:             project.Godot,
		Jobs:              project.Jobs,
		WarmWorkers:       project.WarmWorkers,
		WorkerIdleTimeout: time.Duration(project.WorkerIdleTimeout).String(),
		WorkerMaxRuns:     project.WorkerMaxRuns,
		CaseTimeout:       time.Duration(project.CaseTimeout).String(),
		OnlyMode:          project.OnlyMode,
		Partition:         project.Partition,
		LeakCheck: model.ConfigLeakCheck{
			Policy: project.LeakCheck.Policy,
			Ignore: ignore,
		},
		TestDoubles: doubles,
	}
}

// ToModelUserSection converts a UserSnapshot into the read-only user section
// emitted by `gdtest config show --json`.
func ToModelUserSection(snapshot UserSnapshot) model.ConfigUserSection {
	return model.ConfigUserSection{
		Exists: snapshot.Exists,
		Effective: model.ConfigEffectiveUser{
			MaxWorkers:          snapshot.User.MaxWorkers,
			MemoryBudgetMB:      snapshot.User.MemoryBudgetMB,
			WorkerMaxAge:        time.Duration(snapshot.User.WorkerMaxAge).String(),
			LogLevel:            snapshot.User.LogLevel,
			Godot:               snapshot.User.Godot,
			CacheMaxAge:         time.Duration(snapshot.User.CacheMaxAge).String(),
			CacheManifestMaxAge: time.Duration(snapshot.User.CacheManifestMaxAge).String(),
			CacheMaxBytes:       snapshot.User.CacheMaxBytes,
		},
		Sources: ComputeUserSources(snapshot.Present),
	}
}

// SchemaMetadata returns the legal project keys, user keys, enums, defaults,
// and validation constraints for editor and tool consumers.
func SchemaMetadata() model.ConfigSchemaMetadata {
	projectDefaults := Defaults()
	userDefaults := UserDefaults()
	zeroInt64 := int64(0)
	oneInt64 := int64(1)
	oneItem := 1
	maxProfiles := model.MaxProfiles

	return model.ConfigSchemaMetadata{
		ProjectKeys: slices.Clone(CanonicalProjectKeys),
		UserKeys:    slices.Clone(CanonicalUserKeys),
		Constraints: map[string]model.ConfigFieldConstraint{
			"tests": {
				Type:              "string_array",
				Default:           projectDefaults.Tests,
				MinItems:          &oneItem,
				EditableInProject: true,
			},
			"benchmarks": {
				Type:              "string_array",
				Default:           projectDefaults.Benchmarks,
				MinItems:          &oneItem,
				EditableInProject: true,
			},
			"exclude": {
				Type:              "string_array",
				Default:           projectDefaults.Exclude,
				EditableInProject: true,
			},
			"linked_roots": {
				Type:              "string_array",
				Default:           []string{},
				EditableInProject: true,
				Notes:             "Clean project-relative forward-slashed paths without .., .godot, or .git",
			},
			"godot": {
				Type:              "string",
				Default:           projectDefaults.Godot,
				NonEmpty:          true,
				EditableInProject: true,
				InvocationFlag:    "--godot",
			},
			"jobs": {
				Type:              "integer",
				Default:           projectDefaults.Jobs,
				Minimum:           &zeroInt64,
				EditableInProject: true,
				InvocationFlag:    "--jobs",
				Notes:             "0 uses automatic concurrency bounded by the daemon limit",
			},
			"warm_workers": {
				Type:              "integer",
				Default:           projectDefaults.WarmWorkers,
				Minimum:           &zeroInt64,
				EditableInProject: true,
			},
			"worker_idle_timeout": {
				Type:              "duration",
				Default:           time.Duration(projectDefaults.WorkerIdleTimeout).String(),
				MustBePositive:    true,
				EditableInProject: true,
			},
			"worker_max_runs": {
				Type:              "integer",
				Default:           projectDefaults.WorkerMaxRuns,
				Minimum:           &oneInt64,
				EditableInProject: true,
			},
			"case_timeout": {
				Type:              "duration",
				Default:           time.Duration(projectDefaults.CaseTimeout).String(),
				MustBePositive:    true,
				EditableInProject: true,
			},
			"only_mode": {
				Type:              "enum",
				Values:            []string{"auto", "ignore", "require", "forbid"},
				Default:           projectDefaults.OnlyMode,
				EditableInProject: true,
				InvocationFlag:    "--only",
			},
			"partition": {
				Type:              "enum",
				Values:            []string{shard.ModeFile, shard.ModeSuite, shard.ModeCase},
				Default:           projectDefaults.Partition,
				EditableInProject: true,
				InvocationFlag:    "--partition",
			},
			"leak_check.policy": {
				Type:              "enum",
				Values:            []string{"fail", "warn", "off"},
				Default:           projectDefaults.LeakCheck.Policy,
				EditableInProject: true,
			},
			"leak_check.ignore": {
				Type:              "string_array",
				Default:           []string{},
				EditableInProject: true,
				Notes:             "Unique res://...gd script paths or valid GDScript class identifiers",
			},
			"test_doubles": {
				Type:              "object_array",
				Default:           []any{},
				EditableInProject: true,
			},
			"profiles": {
				Type:              "profile_map",
				Default:           map[string]any{},
				MaxItems:          &maxProfiles,
				EditableInProject: true,
			},
			"profiles.*.tag_match": {
				Type:              "enum",
				Values:            []string{string(model.TagMatchAny), string(model.TagMatchAll)},
				Default:           string(model.TagMatchAny),
				EditableInProject: true,
			},
			"max_workers": {
				Type:              "integer",
				Default:           userDefaults.MaxWorkers,
				Minimum:           &oneInt64,
				EditableInProject: false,
			},
			"memory_budget_mb": {
				Type:              "integer",
				Default:           userDefaults.MemoryBudgetMB,
				Minimum:           &zeroInt64,
				EditableInProject: false,
			},
			"worker_max_age": {
				Type:              "duration",
				Default:           time.Duration(userDefaults.WorkerMaxAge).String(),
				MustBePositive:    true,
				EditableInProject: false,
			},
			"log_level": {
				Type:              "enum",
				Values:            []string{"debug", "info", "warn", "error"},
				Default:           userDefaults.LogLevel,
				EditableInProject: false,
			},
			"cache_max_age": {
				Type:              "duration",
				Default:           time.Duration(userDefaults.CacheMaxAge).String(),
				MustBePositive:    true,
				MinimumDuration:   MinimumCacheAge.String(),
				EditableInProject: false,
			},
			"cache_manifest_max_age": {
				Type:              "duration",
				Default:           time.Duration(userDefaults.CacheManifestMaxAge).String(),
				MustBePositive:    true,
				MinimumDuration:   MinimumCacheAge.String(),
				EditableInProject: false,
			},
			"cache_max_bytes": {
				Type:              "integer",
				Default:           userDefaults.CacheMaxBytes,
				Minimum:           &zeroInt64,
				EditableInProject: false,
			},
		},
	}
}
