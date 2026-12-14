// Package config loads strict project configuration and applies safe defaults.
package config

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/shard"
)

// Filename is the optional project configuration file.
const Filename = "gdtest.json"

// MaxConfigBytes bounds configuration and patch inputs so malformed files fail closed.
const MaxConfigBytes = model.ConfigMaxInputBytes

// RevisionAbsent identifies an absent gdtest.json file in revision checks.
const RevisionAbsent = model.ConfigRevisionAbsent

// FieldError attaches the offending configuration field path to a parse or validation error.
type FieldError struct {
	Field   string
	Message string
	Err     error
}

func (e *FieldError) Error() string {
	if e.Message != "" {
		return e.Message
	}
	if e.Err != nil {
		return e.Err.Error()
	}
	return fmt.Sprintf("invalid configuration field %q", e.Field)
}

func (e *FieldError) Unwrap() error { return e.Err }

// RevisionMismatchError reports that gdtest.json changed concurrently since the caller read it.
type RevisionMismatchError struct {
	Expected string
	Actual   string
}

func (e *RevisionMismatchError) Error() string {
	return fmt.Sprintf(
		"%s revision mismatch: expected %s, found %s; reload configuration and retry",
		Filename, e.Expected, e.Actual,
	)
}

// UnsafeTargetError reports that a configuration target is a symlink or non-regular file.
type UnsafeTargetError struct {
	Target string
	Reason string
}

func (e *UnsafeTargetError) Error() string {
	return fmt.Sprintf("%s: %s", e.Target, e.Reason)
}

// IOError reports a bounded filesystem read or atomic write failure.
type IOError struct {
	Op     string
	Target string
	Err    error
}

func (e *IOError) Error() string {
	return fmt.Sprintf("%s %s: %v", e.Op, e.Target, e.Err)
}

func (e *IOError) Unwrap() error { return e.Err }

// ProjectFileSnapshot holds the raw bytes, mode, and deterministic revision of gdtest.json.
type ProjectFileSnapshot struct {
	Exists   bool
	Data     []byte
	Revision string
	Mode     fs.FileMode
}

// DecodedProject holds a strictly decoded project configuration together with
// exact key presence and raw top-level JSON fields for lossless patching.
type DecodedProject struct {
	Project   Project
	Present   map[string]bool
	RawFields map[string]json.RawMessage
}

// Revision returns the deterministic lowercase SHA-256 hex digest of exact config bytes.
func Revision(data []byte) string {
	digest := sha256.Sum256(data)
	return hex.EncodeToString(digest[:])
}

// ReadProjectFile inspects and reads gdtest.json with Lstat and size bounds.
// Symbolic links and non-regular files fail closed without following them.
func ReadProjectFile(root string) (ProjectFileSnapshot, error) {
	targetPath := filepath.Join(root, Filename)
	info, err := os.Lstat(targetPath)
	switch {
	case errors.Is(err, fs.ErrNotExist):
		return ProjectFileSnapshot{
			Exists:   false,
			Revision: RevisionAbsent,
			Mode:     0o644,
		}, nil
	case err != nil:
		return ProjectFileSnapshot{}, &IOError{Op: "read", Target: targetPath, Err: err}
	case info.Mode()&fs.ModeSymlink != 0:
		return ProjectFileSnapshot{}, &UnsafeTargetError{
			Target: Filename,
			Reason: "refusing to access configuration through a symbolic link",
		}
	case !info.Mode().IsRegular():
		return ProjectFileSnapshot{}, &UnsafeTargetError{
			Target: Filename,
			Reason: "configuration path exists and is not a regular file",
		}
	case info.Size() > MaxConfigBytes:
		return ProjectFileSnapshot{}, &IOError{
			Op:     "read",
			Target: targetPath,
			Err:    fmt.Errorf("configuration size %d bytes exceeds maximum %d bytes", info.Size(), MaxConfigBytes),
		}
	}

	file, err := os.Open(targetPath)
	if err != nil {
		return ProjectFileSnapshot{}, &IOError{Op: "read", Target: targetPath, Err: err}
	}
	defer func() { _ = file.Close() }()

	openedInfo, err := file.Stat()
	if err != nil {
		return ProjectFileSnapshot{}, &IOError{Op: "read", Target: targetPath, Err: err}
	}
	if !openedInfo.Mode().IsRegular() {
		return ProjectFileSnapshot{}, &UnsafeTargetError{
			Target: Filename,
			Reason: "configuration path is not a regular file",
		}
	}
	if !os.SameFile(info, openedInfo) {
		return ProjectFileSnapshot{}, &UnsafeTargetError{
			Target: Filename,
			Reason: "configuration target changed while opening",
		}
	}
	data, err := readBounded(file, MaxConfigBytes)
	if err != nil {
		return ProjectFileSnapshot{}, &IOError{Op: "read", Target: targetPath, Err: err}
	}
	mode := openedInfo.Mode().Perm()
	if mode == 0 {
		mode = 0o644
	}
	return ProjectFileSnapshot{
		Exists:   true,
		Data:     data,
		Revision: Revision(data),
		Mode:     mode,
	}, nil
}

func readBounded(reader io.Reader, limit int64) ([]byte, error) {
	data, err := io.ReadAll(io.LimitReader(reader, limit+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > limit {
		return nil, fmt.Errorf("input exceeds maximum %d bytes", limit)
	}
	return data, nil
}

// Duration is a JSON duration string.
type Duration time.Duration

// UnmarshalJSON parses a quoted time.Duration.
func (d *Duration) UnmarshalJSON(data []byte) error {
	var text string
	if err := json.Unmarshal(data, &text); err != nil {
		return errors.New("duration must be a string")
	}
	value, err := time.ParseDuration(text)
	if err != nil {
		return fmt.Errorf("invalid duration %q: %w", text, err)
	}
	*d = Duration(value)
	return nil
}

// MarshalJSON emits a quoted time.Duration.
func (d Duration) MarshalJSON() ([]byte, error) {
	return json.Marshal(time.Duration(d).String())
}

// Project is the strict project-level configuration.
type Project struct {
	Tests             []string     `json:"tests"`
	Benchmarks        []string     `json:"benchmarks"`
	Exclude           []string     `json:"exclude"`
	LinkedRoots       []string     `json:"linked_roots"`
	Godot             string       `json:"godot"`
	Jobs              int          `json:"jobs"`
	WarmWorkers       int          `json:"warm_workers"`
	WorkerIdleTimeout Duration     `json:"worker_idle_timeout"`
	WorkerMaxRuns     int          `json:"worker_max_runs"`
	CaseTimeout       Duration     `json:"case_timeout"`
	OnlyMode          string       `json:"only_mode"`
	Partition         string       `json:"partition"`
	LeakCheck         LeakCheck    `json:"leak_check"`
	TestDoubles       []TestDouble `json:"test_doubles"`
	Profiles          Profiles     `json:"profiles,omitempty"`
}

// LeakCheck configures post-scope node leak detection and exemptions.
type LeakCheck struct {
	Policy string   `json:"policy"`
	Ignore []string `json:"ignore,omitempty"`
}

// ToModel returns a backend-neutral copy of the leak configuration.
func (l LeakCheck) ToModel() model.LeakCheck {
	var ignore []string
	if l.Ignore != nil {
		ignore = append([]string(nil), l.Ignore...)
	}
	return model.LeakCheck{Policy: l.Policy, Ignore: ignore}
}

// UnmarshalJSON strictly decodes leak_check with exact case-sensitive keys,
// defaulting policy to "fail" only when omitted while rejecting null or non-object values.
func (l *LeakCheck) UnmarshalJSON(data []byte) error {
	decoded, _, _, err := decodeLeakCheckStrict(data)
	if err != nil {
		return err
	}
	*l = decoded
	return nil
}

func decodeLeakCheckStrict(data []byte) (LeakCheck, bool, bool, error) {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || trimmed[0] != '{' {
		return LeakCheck{}, false, false, &FieldError{Field: "leak_check", Message: "leak_check must be an object"}
	}
	if err := rejectDuplicateJSONKeysAt(trimmed, "leak_check"); err != nil {
		return LeakCheck{}, false, false, err
	}
	fields, err := decodeExactObjectFields(trimmed, "leak_check")
	if err != nil {
		return LeakCheck{}, false, false, &FieldError{Field: "leak_check", Err: err}
	}
	keys := sortedRawKeys(fields)
	policy := "fail"
	var ignore []string
	policyPresent := false
	ignorePresent := false
	for _, key := range keys {
		rawValue := fields[key]
		switch key {
		case "policy":
			policyPresent = true
			value, decodeErr := decodeStrictString("leak_check.policy", rawValue)
			if decodeErr != nil {
				return LeakCheck{}, false, false, &FieldError{Field: "leak_check.policy", Err: decodeErr}
			}
			policy = value
		case "ignore":
			ignorePresent = true
			values, decodeErr := decodeStrictStringSlice("leak_check.ignore", rawValue)
			if decodeErr != nil {
				return LeakCheck{}, false, false, &FieldError{Field: "leak_check.ignore", Err: decodeErr}
			}
			ignore = values
		default:
			return LeakCheck{}, false, false, &FieldError{
				Field:   "leak_check." + key,
				Message: fmt.Sprintf("leak_check: unknown field %q", key),
			}
		}
	}
	return LeakCheck{Policy: policy, Ignore: ignore}, policyPresent, ignorePresent, nil
}

// TestDouble requests a generated typed test double of one project script.
//
// Source is the project-relative path of the script to double, and Output is
// the project-relative path of the generated script. ClassName names the
// generated class and may be empty, in which case the generated script has no
// class_name.
type TestDouble struct {
	Source    string `json:"source"`
	Output    string `json:"output"`
	ClassName string `json:"class_name"`
}

// UnmarshalJSON strictly decodes one test_doubles entry using exact case-sensitive keys.
func (t *TestDouble) UnmarshalJSON(data []byte) error {
	decoded, err := decodeTestDoubleStrict("test_double", data)
	if err != nil {
		return err
	}
	*t = decoded
	return nil
}

func decodeTestDoubleStrict(prefix string, data []byte) (TestDouble, error) {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || trimmed[0] != '{' {
		return TestDouble{}, &FieldError{Field: prefix, Message: fmt.Sprintf("%s must be an object", prefix)}
	}
	if err := rejectDuplicateJSONKeysAt(trimmed, prefix); err != nil {
		return TestDouble{}, err
	}
	fields, err := decodeExactObjectFields(trimmed, prefix)
	if err != nil {
		return TestDouble{}, &FieldError{Field: prefix, Err: err}
	}
	var entry TestDouble
	for _, key := range sortedRawKeys(fields) {
		rawValue := fields[key]
		switch key {
		case "source":
			value, decodeErr := decodeStrictString(prefix+".source", rawValue)
			if decodeErr != nil {
				return TestDouble{}, &FieldError{Field: prefix + ".source", Err: decodeErr}
			}
			entry.Source = value
		case "output":
			value, decodeErr := decodeStrictString(prefix+".output", rawValue)
			if decodeErr != nil {
				return TestDouble{}, &FieldError{Field: prefix + ".output", Err: decodeErr}
			}
			entry.Output = value
		case "class_name":
			value, decodeErr := decodeStrictString(prefix+".class_name", rawValue)
			if decodeErr != nil {
				return TestDouble{}, &FieldError{Field: prefix + ".class_name", Err: decodeErr}
			}
			entry.ClassName = value
		default:
			return TestDouble{}, &FieldError{
				Field:   prefix + "." + key,
				Message: fmt.Sprintf("%s: unknown field %q", prefix, key),
			}
		}
	}
	return entry, nil
}

func decodeTestDoublesStrict(data []byte) ([]TestDouble, error) {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) || trimmed[0] != '[' {
		return nil, &FieldError{Field: "test_doubles", Message: "test_doubles must be an array"}
	}
	var rawEntries []json.RawMessage
	if err := json.Unmarshal(trimmed, &rawEntries); err != nil {
		return nil, &FieldError{Field: "test_doubles", Message: "test_doubles must be an array of objects"}
	}
	doubles := make([]TestDouble, len(rawEntries))
	for index, rawEntry := range rawEntries {
		entry, err := decodeTestDoubleStrict(fmt.Sprintf("test_doubles[%d]", index), rawEntry)
		if err != nil {
			return nil, err
		}
		doubles[index] = entry
	}
	return doubles, nil
}

// Defaults returns the conventional, conservative project policy.
func Defaults() Project {
	return Project{
		Tests:             []string{"**/*.test.gd"},
		Benchmarks:        []string{"**/*.bench.gd"},
		Exclude:           []string{".godot/**"},
		Godot:             "godot",
		Jobs:              0,
		WarmWorkers:       1,
		WorkerIdleTimeout: Duration(2 * time.Minute),
		WorkerMaxRuns:     100,
		CaseTimeout:       Duration(30 * time.Second),
		OnlyMode:          "auto",
		Partition:         "file",
		LeakCheck:         LeakCheck{Policy: "fail"},
	}
}

// Load reads gdtest.json from root, returning defaults when it does not exist.
func Load(root string) (Project, error) {
	return loadProject(root, Defaults())
}

// LoadWithUser reads project configuration over user-level defaults.
func LoadWithUser(root string, user User) (Project, error) {
	defaults := Defaults()
	defaults.Godot = user.Godot
	return loadProject(root, defaults)
}

func loadProject(root string, defaults Project) (Project, error) {
	snapshot, err := ReadProjectFile(root)
	if err != nil {
		return Project{}, err
	}
	if !snapshot.Exists {
		return defaults, nil
	}
	decoded, err := DecodeProjectBytes(snapshot.Data, defaults)
	if err != nil {
		targetPath := filepath.Join(root, Filename)
		return Project{}, fmt.Errorf("load %s: %w", targetPath, err)
	}
	return decoded.Project, nil
}

// DecodeProjectBytes strictly decodes and validates a bounded gdtest.json document
// over defaults using exact case-sensitive key matching and duplicate-key rejection.
func DecodeProjectBytes(data []byte, defaults Project) (DecodedProject, error) {
	if len(data) > MaxConfigBytes {
		return DecodedProject{}, fmt.Errorf("configuration size %d bytes exceeds maximum %d bytes", len(data), MaxConfigBytes)
	}
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 {
		return DecodedProject{}, errors.New("configuration must be a JSON object")
	}
	if err := rejectDuplicateJSONKeys(trimmed); err != nil {
		return DecodedProject{}, err
	}
	fields, err := decodeExactObjectFields(trimmed, "configuration")
	if err != nil {
		return DecodedProject{}, err
	}

	project := defaults
	present := make(map[string]bool, len(fields)+2)
	rawFields := make(map[string]json.RawMessage, len(fields))
	for _, key := range sortedRawKeys(fields) {
		rawValue := fields[key]
		rawFields[key] = slices.Clone(bytes.TrimSpace(rawValue))
		switch key {
		case "tests":
			values, decodeErr := decodeStrictStringSlice("tests", rawValue)
			if decodeErr != nil {
				return DecodedProject{}, &FieldError{Field: "tests", Err: decodeErr}
			}
			project.Tests = values
			present["tests"] = true
		case "benchmarks":
			values, decodeErr := decodeStrictStringSlice("benchmarks", rawValue)
			if decodeErr != nil {
				return DecodedProject{}, &FieldError{Field: "benchmarks", Err: decodeErr}
			}
			project.Benchmarks = values
			present["benchmarks"] = true
		case "exclude":
			values, decodeErr := decodeStrictStringSlice("exclude", rawValue)
			if decodeErr != nil {
				return DecodedProject{}, &FieldError{Field: "exclude", Err: decodeErr}
			}
			project.Exclude = values
			present["exclude"] = true
		case "linked_roots":
			values, decodeErr := decodeStrictStringSlice("linked_roots", rawValue)
			if decodeErr != nil {
				return DecodedProject{}, &FieldError{Field: "linked_roots", Err: decodeErr}
			}
			project.LinkedRoots = values
			present["linked_roots"] = true
		case "godot":
			value, decodeErr := decodeStrictString("godot", rawValue)
			if decodeErr != nil {
				return DecodedProject{}, &FieldError{Field: "godot", Err: decodeErr}
			}
			project.Godot = value
			present["godot"] = true
		case "jobs":
			value, decodeErr := decodeStrictInt("jobs", rawValue)
			if decodeErr != nil {
				return DecodedProject{}, &FieldError{Field: "jobs", Err: decodeErr}
			}
			project.Jobs = value
			present["jobs"] = true
		case "warm_workers":
			value, decodeErr := decodeStrictInt("warm_workers", rawValue)
			if decodeErr != nil {
				return DecodedProject{}, &FieldError{Field: "warm_workers", Err: decodeErr}
			}
			project.WarmWorkers = value
			present["warm_workers"] = true
		case "worker_idle_timeout":
			value, decodeErr := decodeStrictDuration("worker_idle_timeout", rawValue)
			if decodeErr != nil {
				return DecodedProject{}, &FieldError{Field: "worker_idle_timeout", Err: decodeErr}
			}
			project.WorkerIdleTimeout = value
			present["worker_idle_timeout"] = true
		case "worker_max_runs":
			value, decodeErr := decodeStrictInt("worker_max_runs", rawValue)
			if decodeErr != nil {
				return DecodedProject{}, &FieldError{Field: "worker_max_runs", Err: decodeErr}
			}
			project.WorkerMaxRuns = value
			present["worker_max_runs"] = true
		case "case_timeout":
			value, decodeErr := decodeStrictDuration("case_timeout", rawValue)
			if decodeErr != nil {
				return DecodedProject{}, &FieldError{Field: "case_timeout", Err: decodeErr}
			}
			project.CaseTimeout = value
			present["case_timeout"] = true
		case "only_mode":
			value, decodeErr := decodeStrictString("only_mode", rawValue)
			if decodeErr != nil {
				return DecodedProject{}, &FieldError{Field: "only_mode", Err: decodeErr}
			}
			project.OnlyMode = value
			present["only_mode"] = true
		case "partition":
			value, decodeErr := decodeStrictString("partition", rawValue)
			if decodeErr != nil {
				return DecodedProject{}, &FieldError{Field: "partition", Err: decodeErr}
			}
			project.Partition = value
			present["partition"] = true
		case "leak_check":
			leakCheck, policyPresent, ignorePresent, decodeErr := decodeLeakCheckStrict(rawValue)
			if decodeErr != nil {
				return DecodedProject{}, decodeErr
			}
			project.LeakCheck = leakCheck
			present["leak_check"] = true
			if policyPresent {
				present["leak_check.policy"] = true
			}
			if ignorePresent {
				present["leak_check.ignore"] = true
			}
		case "test_doubles":
			doubles, decodeErr := decodeTestDoublesStrict(rawValue)
			if decodeErr != nil {
				return DecodedProject{}, decodeErr
			}
			project.TestDoubles = doubles
			present["test_doubles"] = true
		case "profiles":
			var profiles Profiles
			if decodeErr := json.Unmarshal(rawValue, &profiles); decodeErr != nil {
				return DecodedProject{}, &FieldError{Field: "profiles", Err: decodeErr}
			}
			project.Profiles = profiles
			present["profiles"] = true
		default:
			return DecodedProject{}, &FieldError{
				Field:   key,
				Message: fmt.Sprintf("unknown field %q", key),
			}
		}
	}
	if err := project.Validate(); err != nil {
		return DecodedProject{}, err
	}
	return DecodedProject{
		Project:   project,
		Present:   present,
		RawFields: rawFields,
	}, nil
}

func decodeExactObjectFields(data []byte, label string) (map[string]json.RawMessage, error) {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || trimmed[0] != '{' {
		return nil, fmt.Errorf("%s must be an object", label)
	}
	decoder := json.NewDecoder(bytes.NewReader(trimmed))
	var fields map[string]json.RawMessage
	if err := decoder.Decode(&fields); err != nil {
		return nil, err
	}
	if fields == nil {
		return nil, fmt.Errorf("%s must be an object", label)
	}
	var trailing any
	if err := decoder.Decode(&trailing); !errors.Is(err, io.EOF) {
		return nil, fmt.Errorf("unexpected content after %s", label)
	}
	return fields, nil
}

func sortedRawKeys(fields map[string]json.RawMessage) []string {
	keys := make([]string, 0, len(fields))
	for key := range fields {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	return keys
}

func decodeStrictInt(field string, data []byte) (int, error) {
	value, err := decodeStrictInt64(field, data)
	if err != nil {
		return 0, err
	}
	if value < int64(minInt) || value > int64(maxInt) {
		return 0, fmt.Errorf("%s is out of integer range", field)
	}
	return int(value), nil
}

const (
	maxInt = int(^uint(0) >> 1)
	minInt = -maxInt - 1
)

func decodeStrictInt64(field string, data []byte) (int64, error) {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) {
		return 0, fmt.Errorf("%s must be an integer", field)
	}
	decoder := json.NewDecoder(bytes.NewReader(trimmed))
	decoder.UseNumber()
	token, err := decoder.Token()
	if err != nil {
		return 0, fmt.Errorf("%s must be an integer", field)
	}
	number, ok := token.(json.Number)
	if !ok {
		return 0, fmt.Errorf("%s must be an integer", field)
	}
	var trailing any
	if err := decoder.Decode(&trailing); !errors.Is(err, io.EOF) {
		return 0, fmt.Errorf("%s must be an integer", field)
	}
	parsed, err := strconv.ParseInt(string(number), 10, 64)
	if err != nil {
		return 0, fmt.Errorf("%s must be an integer", field)
	}
	return parsed, nil
}

func decodeStrictDuration(field string, data []byte) (Duration, error) {
	text, err := decodeStrictString(field, data)
	if err != nil {
		return 0, fmt.Errorf("%s: duration must be a string", field)
	}
	value, err := time.ParseDuration(text)
	if err != nil {
		return 0, fmt.Errorf("%s: invalid duration %q: %w", field, text, err)
	}
	return Duration(value), nil
}

var classNamePattern = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*$`)

// generatedDoubleRuntimePrefix is the directory of the shipped runtime, which
// generated doubles must never overwrite.
const generatedDoubleRuntimePrefix = "addons/gdtest/"

// Validate rejects unsafe or nonsensical project policy.
func (c Project) Validate() error {
	if len(c.Tests) == 0 {
		return &FieldError{Field: "tests", Message: "tests must contain at least one pattern"}
	}
	if len(c.Benchmarks) == 0 {
		return &FieldError{Field: "benchmarks", Message: "benchmarks must contain at least one pattern"}
	}
	if c.Godot == "" {
		return &FieldError{Field: "godot", Message: "godot must not be empty"}
	}
	if c.Jobs < 0 {
		return &FieldError{Field: "jobs", Message: "jobs and warm_workers must be non-negative; worker_max_runs must be positive"}
	}
	if c.WarmWorkers < 0 {
		return &FieldError{Field: "warm_workers", Message: "jobs and warm_workers must be non-negative; worker_max_runs must be positive"}
	}
	if c.WorkerMaxRuns < 1 {
		return &FieldError{Field: "worker_max_runs", Message: "jobs and warm_workers must be non-negative; worker_max_runs must be positive"}
	}
	if time.Duration(c.WorkerIdleTimeout) <= 0 {
		return &FieldError{Field: "worker_idle_timeout", Message: "worker_idle_timeout must be positive"}
	}
	if time.Duration(c.CaseTimeout) <= 0 {
		return &FieldError{Field: "case_timeout", Message: "case_timeout must be positive"}
	}
	switch c.OnlyMode {
	case "auto", "ignore", "require", "forbid":
	default:
		return &FieldError{Field: "only_mode", Message: fmt.Sprintf("only_mode %q must be auto, ignore, require, or forbid", c.OnlyMode)}
	}
	switch c.Partition {
	case shard.ModeFile, shard.ModeSuite, shard.ModeCase:
	default:
		return &FieldError{Field: "partition", Message: fmt.Sprintf("partition %q must be %s, %s, or %s", c.Partition, shard.ModeFile, shard.ModeSuite, shard.ModeCase)}
	}
	if err := validateLinkedRoots(c.LinkedRoots); err != nil {
		return &FieldError{Field: "linked_roots", Err: err}
	}
	if err := validateLeakCheck(c.LeakCheck); err != nil {
		return err
	}
	if err := validateTestDoubles(c.TestDoubles); err != nil {
		return &FieldError{Field: "test_doubles", Err: err}
	}
	if err := validateProfiles(c.Profiles); err != nil {
		return &FieldError{Field: "profiles", Err: err}
	}
	return nil
}

// NormalizeLinkedRoot validates one trusted directory link and returns its
// slash-separated project-relative form.
func NormalizeLinkedRoot(value string) (string, error) {
	switch {
	case value == "":
		return "", errors.New("linked_roots: must not be empty")
	case strings.TrimSpace(value) != value:
		return "", fmt.Errorf("linked_roots: %q must not begin or end with whitespace", value)
	case strings.Contains(value, `\`):
		return "", fmt.Errorf("linked_roots: %q must use forward slashes", value)
	case path.IsAbs(value) || (len(value) >= 2 && value[1] == ':'):
		return "", fmt.Errorf("linked_roots: %q must be project-relative", value)
	case path.Clean(value) != value:
		return "", fmt.Errorf("linked_roots: %q must be a clean relative path", value)
	case value == ".":
		return "", errors.New("linked_roots: must not name the project root")
	case slices.Contains(strings.Split(value, "/"), ".."):
		return "", fmt.Errorf("linked_roots: %q must not contain a parent directory segment", value)
	case slices.ContainsFunc(strings.Split(value, "/"), func(segment string) bool {
		return slices.Contains(unsafePathSegments, strings.ToLower(segment))
	}):
		return "", fmt.Errorf("linked_roots: %q must not contain a .godot or .git segment", value)
	}
	return value, nil
}

func validateLinkedRoots(linkedRoots []string) error {
	seen := make(map[string]struct{}, len(linkedRoots))
	for _, entry := range linkedRoots {
		normalized, err := NormalizeLinkedRoot(entry)
		if err != nil {
			return err
		}
		if _, exists := seen[normalized]; exists {
			return fmt.Errorf("linked_roots: %q is listed twice", normalized)
		}
		seen[normalized] = struct{}{}
	}
	return nil
}

func validateLeakCheck(leakCheck LeakCheck) error {
	switch leakCheck.Policy {
	case "fail", "warn", "off":
	default:
		return &FieldError{
			Field:   "leak_check.policy",
			Message: fmt.Sprintf("leak_check.policy %q must be fail, warn, or off", leakCheck.Policy),
		}
	}
	if err := leakCheck.ToModel().Validate(); err != nil {
		return &FieldError{Field: "leak_check.ignore", Err: err}
	}
	return nil
}

func validateTestDoubles(doubles []TestDouble) error {
	sources := make(map[string]int, len(doubles))
	outputs := make(map[string]int, len(doubles))
	classNames := make(map[string]int, len(doubles))
	for index, double := range doubles {
		if err := validateDoubleProjectPath(index, "source", double.Source); err != nil {
			return err
		}
		if err := validateDoubleProjectPath(index, "output", double.Output); err != nil {
			return err
		}
		if strings.HasPrefix(strings.ToLower(double.Output), generatedDoubleRuntimePrefix) {
			return fmt.Errorf("test_doubles[%d].output: must not be under %s", index, generatedDoubleRuntimePrefix)
		}
		if first, exists := sources[double.Source]; exists {
			return fmt.Errorf("test_doubles[%d].source: %q duplicates test_doubles[%d].source", index, double.Source, first)
		}
		sources[double.Source] = index
		// Outputs are compared case-insensitively because two paths differing only
		// in case name one file on case-insensitive filesystems such as macOS.
		folded := strings.ToLower(double.Output)
		if first, exists := outputs[folded]; exists {
			return fmt.Errorf("test_doubles[%d].output: %q duplicates test_doubles[%d].output", index, double.Output, first)
		}
		outputs[folded] = index
		if double.ClassName == "" {
			continue
		}
		if !classNamePattern.MatchString(double.ClassName) {
			return fmt.Errorf("test_doubles[%d].class_name: %q is not a valid GDScript identifier", index, double.ClassName)
		}
		if first, exists := classNames[double.ClassName]; exists {
			return fmt.Errorf("test_doubles[%d].class_name: %q duplicates test_doubles[%d].class_name", index, double.ClassName, first)
		}
		classNames[double.ClassName] = index
	}
	foldedSources := make(map[string]int, len(doubles))
	for index, double := range doubles {
		if _, exists := foldedSources[strings.ToLower(double.Source)]; !exists {
			foldedSources[strings.ToLower(double.Source)] = index
		}
	}
	for index, double := range doubles {
		if first, exists := foldedSources[strings.ToLower(double.Output)]; exists {
			return fmt.Errorf("test_doubles[%d].output: %q is also test_doubles[%d].source", index, double.Output, first)
		}
	}
	return nil
}

// unsafePathSegments name the engine and version-control directories that
// project tooling must never treat as project content, so neither a generated
// output nor a trusted directory link may sit beneath one.
var unsafePathSegments = []string{".godot", ".git"}

func validateDoubleProjectPath(index int, field string, value string) error {
	location := fmt.Sprintf("test_doubles[%d].%s", index, field)
	switch {
	case value == "":
		return fmt.Errorf("%s: must not be empty", location)
	case strings.ContainsFunc(value, isEmbeddingUnsafeRune):
		return fmt.Errorf("%s: %q must not contain a double quote or control character", location, value)
	case strings.TrimSpace(value) != value:
		return fmt.Errorf("%s: %q must not begin or end with whitespace", location, value)
	case strings.Contains(value, `\`):
		return fmt.Errorf("%s: %q must use forward slashes", location, value)
	case path.IsAbs(value) || (len(value) >= 2 && value[1] == ':'):
		return fmt.Errorf("%s: %q must be project-relative", location, value)
	case path.Clean(value) != value:
		return fmt.Errorf("%s: %q must be a clean relative path", location, value)
	case slices.Contains(strings.Split(value, "/"), ".."):
		return fmt.Errorf("%s: %q must not contain a parent directory segment", location, value)
	case slices.ContainsFunc(strings.Split(value, "/"), func(segment string) bool {
		return slices.Contains(unsafePathSegments, strings.ToLower(segment))
	}):
		return fmt.Errorf("%s: %q must not contain a .godot or .git segment", location, value)
	case !strings.HasSuffix(value, ".gd"):
		return fmt.Errorf("%s: %q must end in .gd", location, value)
	}
	return nil
}

// isEmbeddingUnsafeRune reports whether r would break a GDScript string literal
// or the ownership marker line that embeds a double path.
func isEmbeddingUnsafeRune(r rune) bool {
	return r == '"' || r < 0x20 || r == 0x7f
}
