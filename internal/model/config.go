package model

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"slices"
	"strings"
)

// ConfigSchemaVersion is the public schema version for `gdtest config ... --json`.
const ConfigSchemaVersion = 1

// Configuration machine output and input bounds keep CLI payloads finite.
const (
	ConfigMaxDocumentBytes = 4 << 20
	ConfigMaxJSONNesting   = 32
	ConfigMaxInputBytes    = 1 << 20
	ConfigRevisionAbsent   = "absent"
)

// ConfigStatus values distinguish valid configuration results from failures.
const (
	ConfigStatusOK    = "ok"
	ConfigStatusError = "error"
)

// ConfigSource values report the winning configuration layer for each setting.
const (
	ConfigSourceDefault    = "default"
	ConfigSourceUser       = "user"
	ConfigSourceProject    = "project"
	ConfigSourceInvocation = "invocation"
)

// ConfigValidateMode values report which validation path ran.
const (
	ConfigValidateModeProject   = "project"
	ConfigValidateModeCandidate = "candidate"
	ConfigValidateModePatch     = "patch"
)

// ConfigFileState reports the presence and content revision of gdtest.json
// without disclosing absolute filesystem paths.
type ConfigFileState struct {
	Exists   bool   `json:"exists"`
	Revision string `json:"revision"`
}

// ConfigDiagnostic is a structured configuration, patch, revision, or I/O finding.
type ConfigDiagnostic struct {
	Code    string `json:"code"`
	Field   string `json:"field,omitempty"`
	Message string `json:"message"`
}

// ConfigTestDouble describes one backend-neutral test double entry in config output.
type ConfigTestDouble struct {
	Source    string `json:"source"`
	Output    string `json:"output"`
	ClassName string `json:"class_name,omitempty"`
}

// ConfigLeakCheck describes the effective post-scope leak detection configuration.
type ConfigLeakCheck struct {
	Policy string   `json:"policy"`
	Ignore []string `json:"ignore"`
}

// ConfigEffectiveProject holds the resolved project configuration values.
type ConfigEffectiveProject struct {
	Tests             []string           `json:"tests"`
	Benchmarks        []string           `json:"benchmarks"`
	Exclude           []string           `json:"exclude"`
	LinkedRoots       []string           `json:"linked_roots"`
	Godot             string             `json:"godot"`
	Jobs              int                `json:"jobs"`
	WarmWorkers       int                `json:"warm_workers"`
	WorkerIdleTimeout string             `json:"worker_idle_timeout"`
	WorkerMaxRuns     int                `json:"worker_max_runs"`
	CaseTimeout       string             `json:"case_timeout"`
	OnlyMode          string             `json:"only_mode"`
	Partition         string             `json:"partition"`
	LeakCheck         ConfigLeakCheck    `json:"leak_check"`
	TestDoubles       []ConfigTestDouble `json:"test_doubles"`
}

// ConfigEffectiveUser holds the read-only effective user-level policy values.
type ConfigEffectiveUser struct {
	MaxWorkers          int    `json:"max_workers"`
	MemoryBudgetMB      int    `json:"memory_budget_mb"`
	WorkerMaxAge        string `json:"worker_max_age"`
	LogLevel            string `json:"log_level"`
	Godot               string `json:"godot"`
	CacheMaxAge         string `json:"cache_max_age"`
	CacheManifestMaxAge string `json:"cache_manifest_max_age"`
	CacheMaxBytes       int64  `json:"cache_max_bytes"`
}

// ConfigUserSection describes effective read-only user settings and their sources
// without disclosing user home filesystem paths.
type ConfigUserSection struct {
	Exists    bool                `json:"exists"`
	Effective ConfigEffectiveUser `json:"effective"`
	Sources   map[string]string   `json:"sources"`
}

// ConfigFieldConstraint describes the type, default, legal values, and bounds
// for one configuration setting so editors do not hardcode stale metadata.
type ConfigFieldConstraint struct {
	Type              string   `json:"type"`
	Values            []string `json:"values,omitempty"`
	Default           any      `json:"default,omitempty"`
	Minimum           *int64   `json:"minimum,omitempty"`
	MinItems          *int     `json:"min_items,omitempty"`
	MaxItems          *int     `json:"max_items,omitempty"`
	NonEmpty          bool     `json:"non_empty,omitempty"`
	MustBePositive    bool     `json:"must_be_positive,omitempty"`
	MinimumDuration   string   `json:"minimum_duration,omitempty"`
	EditableInProject bool     `json:"editable_in_project"`
	InvocationFlag    string   `json:"invocation_flag,omitempty"`
	Notes             string   `json:"notes,omitempty"`
}

// ConfigSchemaMetadata publishes legal project keys, user keys, and field rules.
type ConfigSchemaMetadata struct {
	ProjectKeys []string                         `json:"project_keys"`
	UserKeys    []string                         `json:"user_keys"`
	Constraints map[string]ConfigFieldConstraint `json:"constraints"`
}

// ConfigShowDocument is the versioned, bounded output of `gdtest config show --json`.
type ConfigShowDocument struct {
	SchemaVersion     int                         `json:"schema_version"`
	Status            string                      `json:"status"`
	ProjectFile       *ConfigFileState            `json:"project_file,omitempty"`
	ConfigFingerprint string                      `json:"config_fingerprint,omitempty"`
	Effective         *ConfigEffectiveProject     `json:"effective,omitempty"`
	Sources           map[string]string           `json:"sources,omitempty"`
	ProjectOverrides  *map[string]json.RawMessage `json:"project_overrides,omitempty"`
	User              *ConfigUserSection          `json:"user,omitempty"`
	Profiles          []ProfileSummary            `json:"profiles"`
	Schema            *ConfigSchemaMetadata       `json:"schema,omitempty"`
	Diagnostics       []ConfigDiagnostic          `json:"diagnostics,omitempty"`
}

// ConfigValidateDocument is the versioned, bounded output of `gdtest config validate --json`.
type ConfigValidateDocument struct {
	SchemaVersion     int                         `json:"schema_version"`
	Status            string                      `json:"status"`
	Valid             bool                        `json:"valid"`
	Mode              string                      `json:"mode"`
	ProjectFile       *ConfigFileState            `json:"project_file,omitempty"`
	CandidateRevision string                      `json:"candidate_revision,omitempty"`
	ConfigFingerprint string                      `json:"config_fingerprint,omitempty"`
	Effective         *ConfigEffectiveProject     `json:"effective,omitempty"`
	Sources           map[string]string           `json:"sources,omitempty"`
	ProjectOverrides  *map[string]json.RawMessage `json:"project_overrides,omitempty"`
	Profiles          []ProfileSummary            `json:"profiles"`
	ProjectJSON       string                      `json:"project_json,omitempty"`
	Diagnostics       []ConfigDiagnostic          `json:"diagnostics,omitempty"`
}

// ConfigApplyDocument is the versioned, bounded output of `gdtest config apply --json`.
type ConfigApplyDocument struct {
	SchemaVersion     int                         `json:"schema_version"`
	Status            string                      `json:"status"`
	DryRun            bool                        `json:"dry_run"`
	Applied           bool                        `json:"applied"`
	Changed           bool                        `json:"changed"`
	ProjectFile       *ConfigFileState            `json:"project_file,omitempty"`
	PreviousRevision  string                      `json:"previous_revision,omitempty"`
	NextRevision      string                      `json:"next_revision,omitempty"`
	ConfigFingerprint string                      `json:"config_fingerprint,omitempty"`
	Effective         *ConfigEffectiveProject     `json:"effective,omitempty"`
	Sources           map[string]string           `json:"sources,omitempty"`
	ProjectOverrides  *map[string]json.RawMessage `json:"project_overrides,omitempty"`
	Profiles          []ProfileSummary            `json:"profiles"`
	ProjectJSON       string                      `json:"project_json,omitempty"`
	Diagnostics       []ConfigDiagnostic          `json:"diagnostics,omitempty"`
}

// NewConfigShowErrorDocument builds a fail-closed error document for `config show --json`.
func NewConfigShowErrorDocument(diagnostics []ConfigDiagnostic) ConfigShowDocument {
	return ConfigShowDocument{
		SchemaVersion: ConfigSchemaVersion,
		Status:        ConfigStatusError,
		Profiles:      []ProfileSummary{},
		Diagnostics:   normalizeConfigDiagnostics(diagnostics),
	}
}

// NewConfigValidateErrorDocument builds a fail-closed error document for `config validate --json`.
func NewConfigValidateErrorDocument(mode string, projectFile *ConfigFileState, diagnostics []ConfigDiagnostic) ConfigValidateDocument {
	if mode == "" {
		mode = ConfigValidateModeProject
	}
	return ConfigValidateDocument{
		SchemaVersion: ConfigSchemaVersion,
		Status:        ConfigStatusError,
		Valid:         false,
		Mode:          mode,
		ProjectFile:   cloneConfigFileState(projectFile),
		Profiles:      []ProfileSummary{},
		Diagnostics:   normalizeConfigDiagnostics(diagnostics),
	}
}

// NewConfigApplyErrorDocument builds a fail-closed error document for `config apply --json`.
func NewConfigApplyErrorDocument(dryRun bool, projectFile *ConfigFileState, diagnostics []ConfigDiagnostic) ConfigApplyDocument {
	return ConfigApplyDocument{
		SchemaVersion: ConfigSchemaVersion,
		Status:        ConfigStatusError,
		DryRun:        dryRun,
		Applied:       false,
		Changed:       false,
		ProjectFile:   cloneConfigFileState(projectFile),
		Profiles:      []ProfileSummary{},
		Diagnostics:   normalizeConfigDiagnostics(diagnostics),
	}
}

// EncodeConfigShow validates and encodes a bounded `gdtest config show --json` document.
func EncodeConfigShow(document ConfigShowDocument) ([]byte, error) {
	document.Profiles = normalizeProfileSummaries(document.Profiles)
	if document.Effective != nil {
		normalized := normalizeEffectiveProject(*document.Effective)
		document.Effective = &normalized
	}
	if err := document.Validate(); err != nil {
		return nil, err
	}
	return encodeBoundedConfigJSON("config show", document)
}

// DecodeConfigShow strictly decodes and validates a `gdtest config show --json` payload.
func DecodeConfigShow(data []byte) (ConfigShowDocument, error) {
	var document ConfigShowDocument
	if err := decodeBoundedConfigJSON("config show", data, &document); err != nil {
		return ConfigShowDocument{}, err
	}
	if err := document.Validate(); err != nil {
		return ConfigShowDocument{}, err
	}
	return document, nil
}

// EncodeConfigValidate validates and encodes a bounded `gdtest config validate --json` document.
func EncodeConfigValidate(document ConfigValidateDocument) ([]byte, error) {
	document.Profiles = normalizeProfileSummaries(document.Profiles)
	if document.Effective != nil {
		normalized := normalizeEffectiveProject(*document.Effective)
		document.Effective = &normalized
	}
	if err := document.Validate(); err != nil {
		return nil, err
	}
	return encodeBoundedConfigJSON("config validate", document)
}

// DecodeConfigValidate strictly decodes and validates a `gdtest config validate --json` payload.
func DecodeConfigValidate(data []byte) (ConfigValidateDocument, error) {
	var document ConfigValidateDocument
	if err := decodeBoundedConfigJSON("config validate", data, &document); err != nil {
		return ConfigValidateDocument{}, err
	}
	if err := document.Validate(); err != nil {
		return ConfigValidateDocument{}, err
	}
	return document, nil
}

// EncodeConfigApply validates and encodes a bounded `gdtest config apply --json` document.
func EncodeConfigApply(document ConfigApplyDocument) ([]byte, error) {
	document.Profiles = normalizeProfileSummaries(document.Profiles)
	if document.Effective != nil {
		normalized := normalizeEffectiveProject(*document.Effective)
		document.Effective = &normalized
	}
	if err := document.Validate(); err != nil {
		return nil, err
	}
	return encodeBoundedConfigJSON("config apply", document)
}

// DecodeConfigApply strictly decodes and validates a `gdtest config apply --json` payload.
func DecodeConfigApply(data []byte) (ConfigApplyDocument, error) {
	var document ConfigApplyDocument
	if err := decodeBoundedConfigJSON("config apply", data, &document); err != nil {
		return ConfigApplyDocument{}, err
	}
	if err := document.Validate(); err != nil {
		return ConfigApplyDocument{}, err
	}
	return document, nil
}

// Validate checks the fail-closed contract of a `config show` JSON document.
func (d ConfigShowDocument) Validate() error {
	if d.SchemaVersion != ConfigSchemaVersion {
		return fmt.Errorf("config schema version %d is unsupported; expected %d", d.SchemaVersion, ConfigSchemaVersion)
	}
	if d.Profiles == nil {
		return errors.New("config show document must include a profiles array")
	}
	switch d.Status {
	case ConfigStatusOK:
		if len(d.Diagnostics) > 0 {
			return errors.New("config show document with status ok must not include diagnostics")
		}
		if d.ProjectFile == nil {
			return errors.New("config show document with status ok requires project_file")
		}
		if err := validateConfigFileState(*d.ProjectFile); err != nil {
			return err
		}
		if strings.TrimSpace(d.ConfigFingerprint) == "" {
			return errors.New("config show document with status ok requires config_fingerprint")
		}
		if d.Effective == nil {
			return errors.New("config show document with status ok requires effective configuration")
		}
		if err := validateConfigSources(d.Sources, false); err != nil {
			return err
		}
		if d.ProjectOverrides == nil {
			return errors.New("config show document with status ok requires project_overrides")
		}
		if d.User == nil {
			return errors.New("config show document with status ok requires user section")
		}
		if err := validateConfigSources(d.User.Sources, true); err != nil {
			return fmt.Errorf("user.sources: %w", err)
		}
		if d.Schema == nil {
			return errors.New("config show document with status ok requires schema metadata")
		}
	case ConfigStatusError:
		if len(d.Diagnostics) == 0 {
			return errors.New("config show document with status error requires at least one diagnostic")
		}
	default:
		return fmt.Errorf("config show document status %q must be %q or %q", d.Status, ConfigStatusOK, ConfigStatusError)
	}
	if err := validateProfileSummaries(d.Profiles); err != nil {
		return err
	}
	return validateConfigDiagnostics(d.Diagnostics)
}

// Validate checks the fail-closed contract of a `config validate` JSON document.
func (d ConfigValidateDocument) Validate() error {
	if d.SchemaVersion != ConfigSchemaVersion {
		return fmt.Errorf("config schema version %d is unsupported; expected %d", d.SchemaVersion, ConfigSchemaVersion)
	}
	if d.Profiles == nil {
		return errors.New("config validate document must include a profiles array")
	}
	switch d.Mode {
	case ConfigValidateModeProject, ConfigValidateModeCandidate, ConfigValidateModePatch:
	default:
		return fmt.Errorf("config validate mode %q is unsupported", d.Mode)
	}
	if d.ProjectFile != nil {
		if err := validateConfigFileState(*d.ProjectFile); err != nil {
			return err
		}
	}
	switch d.Status {
	case ConfigStatusOK:
		if !d.Valid {
			return errors.New("config validate document with status ok must report valid=true")
		}
		if len(d.Diagnostics) > 0 {
			return errors.New("config validate document with status ok must not include diagnostics")
		}
		if d.Effective == nil {
			return errors.New("config validate document with status ok requires effective configuration")
		}
		if err := validateConfigSources(d.Sources, false); err != nil {
			return err
		}
		if d.ProjectOverrides == nil {
			return errors.New("config validate document with status ok requires project_overrides")
		}
	case ConfigStatusError:
		if d.Valid {
			return errors.New("config validate document with status error must report valid=false")
		}
		if len(d.Diagnostics) == 0 {
			return errors.New("config validate document with status error requires at least one diagnostic")
		}
	default:
		return fmt.Errorf("config validate document status %q must be %q or %q", d.Status, ConfigStatusOK, ConfigStatusError)
	}
	if err := validateProfileSummaries(d.Profiles); err != nil {
		return err
	}
	return validateConfigDiagnostics(d.Diagnostics)
}

// Validate checks the fail-closed contract of a `config apply` JSON document.
func (d ConfigApplyDocument) Validate() error {
	if d.SchemaVersion != ConfigSchemaVersion {
		return fmt.Errorf("config schema version %d is unsupported; expected %d", d.SchemaVersion, ConfigSchemaVersion)
	}
	if d.Profiles == nil {
		return errors.New("config apply document must include a profiles array")
	}
	if d.ProjectFile != nil {
		if err := validateConfigFileState(*d.ProjectFile); err != nil {
			return err
		}
	}
	switch d.Status {
	case ConfigStatusOK:
		if len(d.Diagnostics) > 0 {
			return errors.New("config apply document with status ok must not include diagnostics")
		}
		if d.DryRun && d.Applied {
			return errors.New("config apply dry_run document must report applied=false")
		}
		if !d.DryRun && !d.Applied {
			return errors.New("config apply document with status ok and dry_run=false must report applied=true")
		}
		if d.ProjectFile == nil {
			return errors.New("config apply document with status ok requires project_file")
		}
		if !IsValidConfigRevision(d.PreviousRevision) {
			return fmt.Errorf("config apply previous_revision %q is invalid", d.PreviousRevision)
		}
		if !IsValidConfigRevision(d.NextRevision) {
			return fmt.Errorf("config apply next_revision %q is invalid", d.NextRevision)
		}
		if d.Effective == nil {
			return errors.New("config apply document with status ok requires effective configuration")
		}
		if err := validateConfigSources(d.Sources, false); err != nil {
			return err
		}
		if d.ProjectOverrides == nil {
			return errors.New("config apply document with status ok requires project_overrides")
		}
	case ConfigStatusError:
		if d.Applied {
			return errors.New("config apply document with status error must report applied=false")
		}
		if d.Changed {
			return errors.New("config apply document with status error must report changed=false")
		}
		if len(d.Diagnostics) == 0 {
			return errors.New("config apply document with status error requires at least one diagnostic")
		}
	default:
		return fmt.Errorf("config apply document status %q must be %q or %q", d.Status, ConfigStatusOK, ConfigStatusError)
	}
	if err := validateProfileSummaries(d.Profiles); err != nil {
		return err
	}
	return validateConfigDiagnostics(d.Diagnostics)
}

// IsValidConfigRevision reports whether revision is either "absent" or a
// 64-character lowercase SHA-256 hex digest.
func IsValidConfigRevision(revision string) bool {
	if revision == ConfigRevisionAbsent {
		return true
	}
	if len(revision) != 64 {
		return false
	}
	for index := range len(revision) {
		character := revision[index]
		if (character < '0' || character > '9') && (character < 'a' || character > 'f') {
			return false
		}
	}
	return true
}

func validateConfigFileState(state ConfigFileState) error {
	if !IsValidConfigRevision(state.Revision) {
		return fmt.Errorf("project_file.revision %q is invalid", state.Revision)
	}
	if !state.Exists && state.Revision != ConfigRevisionAbsent {
		return fmt.Errorf("project_file.revision must be %q when project file is absent", ConfigRevisionAbsent)
	}
	if state.Exists && state.Revision == ConfigRevisionAbsent {
		return errors.New("project_file.revision must be a SHA-256 digest when project file exists")
	}
	return nil
}

func validateConfigSources(sources map[string]string, userOnly bool) error {
	if len(sources) == 0 {
		return errors.New("sources must not be empty")
	}
	for key, source := range sources {
		if strings.TrimSpace(key) == "" {
			return errors.New("sources contains an empty key")
		}
		switch source {
		case ConfigSourceDefault, ConfigSourceUser:
		case ConfigSourceProject, ConfigSourceInvocation:
			if userOnly {
				return fmt.Errorf("source %q for %q is invalid in user configuration", source, key)
			}
		default:
			return fmt.Errorf("source %q for %q is unsupported", source, key)
		}
	}
	return nil
}

func validateProfileSummaries(profiles []ProfileSummary) error {
	if len(profiles) > MaxProfiles {
		return fmt.Errorf("profiles count %d exceeds maximum %d", len(profiles), MaxProfiles)
	}
	seen := make(map[string]struct{}, len(profiles))
	for index, profile := range profiles {
		if err := ValidateProfileName(profile.Name); err != nil {
			return fmt.Errorf("profiles[%d]: %w", index, err)
		}
		if _, duplicate := seen[profile.Name]; duplicate {
			return fmt.Errorf("profiles[%d]: duplicate profile name %q", index, profile.Name)
		}
		if index > 0 && profiles[index-1].Name > profile.Name {
			return fmt.Errorf("profiles[%d]: %q is out of sorted order after %q", index, profile.Name, profiles[index-1].Name)
		}
		seen[profile.Name] = struct{}{}
		if err := ValidateProfileDescription(profile.Description); err != nil {
			return fmt.Errorf("profiles[%d]: %w", index, err)
		}
		if profile.Selection.TagMatch == "" {
			return fmt.Errorf("profiles[%d].selection.tag_match: must be %q or %q", index, TagMatchAny, TagMatchAll)
		}
		if err := profile.Selection.Validate(fmt.Sprintf("profiles[%d].selection", index)); err != nil {
			return err
		}
	}
	return nil
}

func validateConfigDiagnostics(diagnostics []ConfigDiagnostic) error {
	if len(diagnostics) > ListMaxDiagnostics {
		return fmt.Errorf("config document has %d diagnostics, exceeding maximum %d", len(diagnostics), ListMaxDiagnostics)
	}
	for index, diagnostic := range diagnostics {
		if strings.TrimSpace(diagnostic.Code) == "" {
			return fmt.Errorf("diagnostics[%d]: code must not be empty", index)
		}
		if strings.TrimSpace(diagnostic.Message) == "" {
			return fmt.Errorf("diagnostics[%d]: message must not be empty", index)
		}
		if len(diagnostic.Message) > ListMaxDiagnosticMessageBytes {
			return fmt.Errorf("diagnostics[%d]: message exceeds maximum %d bytes", index, ListMaxDiagnosticMessageBytes)
		}
	}
	return nil
}

func normalizeConfigDiagnostics(diagnostics []ConfigDiagnostic) []ConfigDiagnostic {
	if len(diagnostics) == 0 {
		return []ConfigDiagnostic{{Code: "config.error", Message: "configuration error"}}
	}
	limit := min(len(diagnostics), ListMaxDiagnostics)
	normalized := make([]ConfigDiagnostic, 0, limit)
	for index := range limit {
		code := strings.TrimSpace(diagnostics[index].Code)
		if code == "" {
			code = "config.error"
		}
		message := strings.TrimSpace(diagnostics[index].Message)
		if message == "" {
			message = "configuration error"
		}
		normalized = append(normalized, ConfigDiagnostic{
			Code:    code,
			Field:   strings.TrimSpace(diagnostics[index].Field),
			Message: truncateUTF8Bytes(message, ListMaxDiagnosticMessageBytes),
		})
	}
	return normalized
}

func normalizeProfileSummaries(profiles []ProfileSummary) []ProfileSummary {
	if profiles == nil {
		return []ProfileSummary{}
	}
	copied := make([]ProfileSummary, len(profiles))
	for index, profile := range profiles {
		copied[index] = ProfileSummary{
			Name:        profile.Name,
			Description: profile.Description,
			Selection:   profile.Selection.Normalized(),
		}
	}
	return copied
}

func normalizeEffectiveProject(effective ConfigEffectiveProject) ConfigEffectiveProject {
	normalized := effective
	if normalized.Tests == nil {
		normalized.Tests = []string{}
	} else {
		normalized.Tests = slices.Clone(normalized.Tests)
	}
	if normalized.Benchmarks == nil {
		normalized.Benchmarks = []string{}
	} else {
		normalized.Benchmarks = slices.Clone(normalized.Benchmarks)
	}
	if normalized.Exclude == nil {
		normalized.Exclude = []string{}
	} else {
		normalized.Exclude = slices.Clone(normalized.Exclude)
	}
	if normalized.LinkedRoots == nil {
		normalized.LinkedRoots = []string{}
	} else {
		normalized.LinkedRoots = slices.Clone(normalized.LinkedRoots)
	}
	if normalized.LeakCheck.Ignore == nil {
		normalized.LeakCheck.Ignore = []string{}
	} else {
		normalized.LeakCheck.Ignore = slices.Clone(normalized.LeakCheck.Ignore)
	}
	if normalized.TestDoubles == nil {
		normalized.TestDoubles = []ConfigTestDouble{}
	} else {
		normalized.TestDoubles = slices.Clone(normalized.TestDoubles)
	}
	return normalized
}

func cloneConfigFileState(state *ConfigFileState) *ConfigFileState {
	if state == nil {
		return nil
	}
	copied := *state
	return &copied
}

// RawOverridesPointer returns a non-nil pointer to a defensive copy of overrides
// so empty maps serialize explicitly as `{}` instead of being omitted.
func RawOverridesPointer(overrides map[string]json.RawMessage) *map[string]json.RawMessage {
	copied := make(map[string]json.RawMessage, len(overrides))
	maps.Copy(copied, overrides)
	return &copied
}

func encodeBoundedConfigJSON(label string, value any) ([]byte, error) {
	var buffer bytes.Buffer
	encoder := json.NewEncoder(&buffer)
	encoder.SetEscapeHTML(false)
	if err := encoder.Encode(value); err != nil {
		return nil, fmt.Errorf("encode %s document: %w", label, err)
	}
	data := buffer.Bytes()
	if len(data) > ConfigMaxDocumentBytes {
		return nil, fmt.Errorf("%s output %d bytes exceeds maximum %d bytes", label, len(data), ConfigMaxDocumentBytes)
	}
	if depth := listJSONNesting(data); depth > ConfigMaxJSONNesting {
		return nil, fmt.Errorf("%s output JSON nesting %d exceeds maximum %d", label, depth, ConfigMaxJSONNesting)
	}
	return data, nil
}

func decodeBoundedConfigJSON(label string, data []byte, target any) error {
	if len(data) == 0 {
		return fmt.Errorf("decode %s document: empty input", label)
	}
	if len(data) > ConfigMaxDocumentBytes {
		return fmt.Errorf("decode %s document: payload %d bytes exceeds maximum %d bytes", label, len(data), ConfigMaxDocumentBytes)
	}
	if depth := listJSONNesting(data); depth > ConfigMaxJSONNesting {
		return fmt.Errorf("decode %s document: JSON nesting %d exceeds maximum %d", label, depth, ConfigMaxJSONNesting)
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(target); err != nil {
		return fmt.Errorf("decode %s document: %w", label, err)
	}
	var trailing any
	if err := decoder.Decode(&trailing); !errors.Is(err, io.EOF) {
		return fmt.Errorf("decode %s document: unexpected trailing content", label)
	}
	return nil
}
