package config

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"

	"github.com/cafecito-games/gdtest/internal/model"
)

// Patch describes an explicit, project-only update and/or reset request for gdtest.json.
type Patch struct {
	ExpectedRevision    string
	ExpectedRevisionSet bool
	Set                 map[string]json.RawMessage
	Reset               []string
}

// PatchPlan is the validated dry-run or pre-write result of applying a Patch to gdtest.json.
type PatchPlan struct {
	PreviousExists   bool
	PreviousRevision string
	NextExists       bool
	NextRevision     string
	Changed          bool
	ShouldWrite      bool
	FileMode         fs.FileMode
	CandidateBytes   []byte
	Inspection       Inspection
}

// ApplyResult is the outcome of a validated `config apply` operation.
type ApplyResult struct {
	Plan    PatchPlan
	Applied bool
}

var allowedPatchKeys = func() map[string]struct{} {
	keys := make(map[string]struct{}, len(CanonicalProjectKeys)+2)
	for _, key := range CanonicalProjectKeys {
		keys[key] = struct{}{}
	}
	keys["leak_check.policy"] = struct{}{}
	keys["leak_check.ignore"] = struct{}{}
	return keys
}()

// IsPatchableProjectKey reports whether key is a legal gdtest.json patch target.
func IsPatchableProjectKey(key string) bool {
	_, exists := allowedPatchKeys[key]
	return exists
}

// DecodePatchBytes strictly decodes and validates a bounded JSON patch payload.
func DecodePatchBytes(data []byte) (Patch, error) {
	if len(data) == 0 {
		return Patch{}, errors.New("patch payload must not be empty")
	}
	if len(data) > MaxConfigBytes {
		return Patch{}, fmt.Errorf("patch size %d bytes exceeds maximum %d bytes", len(data), MaxConfigBytes)
	}
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 {
		return Patch{}, errors.New("patch payload must be a JSON object")
	}
	if err := rejectDuplicateJSONKeys(trimmed); err != nil {
		return Patch{}, err
	}
	fields, err := decodeExactObjectFields(trimmed, "patch")
	if err != nil {
		return Patch{}, err
	}

	patch := Patch{
		Set: map[string]json.RawMessage{},
	}
	for _, key := range sortedRawKeys(fields) {
		rawValue := fields[key]
		switch key {
		case "expected_revision":
			value, decodeErr := decodeStrictString("expected_revision", rawValue)
			if decodeErr != nil {
				return Patch{}, &FieldError{Field: "expected_revision", Err: decodeErr}
			}
			if !model.IsValidConfigRevision(value) {
				return Patch{}, &FieldError{
					Field:   "expected_revision",
					Message: fmt.Sprintf("expected_revision %q must be %q or a 64-character lowercase SHA-256 hex digest", value, RevisionAbsent),
				}
			}
			patch.ExpectedRevision = value
			patch.ExpectedRevisionSet = true
		case "set":
			setFields, decodeErr := decodeExactObjectFields(rawValue, "set")
			if decodeErr != nil {
				return Patch{}, &FieldError{Field: "set", Err: decodeErr}
			}
			for _, setKey := range sortedRawKeys(setFields) {
				if !IsPatchableProjectKey(setKey) {
					return Patch{}, &FieldError{
						Field:   setKey,
						Message: fmt.Sprintf("set: unknown or non-project field %q", setKey),
					}
				}
				patch.Set[setKey] = slices.Clone(bytes.TrimSpace(setFields[setKey]))
			}
		case "reset":
			resetKeys, decodeErr := decodeStrictStringSlice("reset", rawValue)
			if decodeErr != nil {
				return Patch{}, &FieldError{Field: "reset", Err: decodeErr}
			}
			seen := make(map[string]struct{}, len(resetKeys))
			for _, resetKey := range resetKeys {
				if !IsPatchableProjectKey(resetKey) {
					return Patch{}, &FieldError{
						Field:   resetKey,
						Message: fmt.Sprintf("reset: unknown or non-project field %q", resetKey),
					}
				}
				if _, duplicate := seen[resetKey]; duplicate {
					return Patch{}, &FieldError{
						Field:   resetKey,
						Message: fmt.Sprintf("reset: duplicate key %q", resetKey),
					}
				}
				seen[resetKey] = struct{}{}
			}
			patch.Reset = resetKeys
		default:
			return Patch{}, &FieldError{
				Field:   key,
				Message: fmt.Sprintf("patch: unknown field %q", key),
			}
		}
	}

	if err := validatePatchConflicts(patch); err != nil {
		return Patch{}, err
	}
	return patch, nil
}

func validatePatchConflicts(patch Patch) error {
	_, setLeakCheck := patch.Set["leak_check"]
	_, setLeakPolicy := patch.Set["leak_check.policy"]
	_, setLeakIgnore := patch.Set["leak_check.ignore"]
	if setLeakCheck && (setLeakPolicy || setLeakIgnore) {
		return &FieldError{
			Field:   "leak_check",
			Message: "patch cannot set both leak_check and leak_check.policy/leak_check.ignore",
		}
	}

	resetSet := make(map[string]struct{}, len(patch.Reset))
	for _, key := range patch.Reset {
		resetSet[key] = struct{}{}
	}
	_, resetLeakCheck := resetSet["leak_check"]
	_, resetLeakPolicy := resetSet["leak_check.policy"]
	_, resetLeakIgnore := resetSet["leak_check.ignore"]
	if resetLeakCheck && (resetLeakPolicy || resetLeakIgnore) {
		return &FieldError{
			Field:   "leak_check",
			Message: "patch cannot reset both leak_check and leak_check.policy/leak_check.ignore",
		}
	}
	for _, key := range sortedRawKeys(patch.Set) {
		if _, conflict := resetSet[key]; conflict {
			return &FieldError{
				Field:   key,
				Message: fmt.Sprintf("patch cannot both set and reset %q", key),
			}
		}
	}
	if setLeakCheck && (resetLeakPolicy || resetLeakIgnore) {
		return &FieldError{
			Field:   "leak_check",
			Message: "patch cannot set leak_check while resetting leak_check sub-keys",
		}
	}
	if resetLeakCheck && (setLeakPolicy || setLeakIgnore) {
		return &FieldError{
			Field:   "leak_check",
			Message: "patch cannot reset leak_check while setting leak_check sub-keys",
		}
	}
	return nil
}

// PlanPatch computes and strictly validates the resulting gdtest.json without
// modifying any file on disk.
func PlanPatch(
	root string,
	userSnapshot UserSnapshot,
	patch Patch,
	requireExpectedRevision bool,
) (PatchPlan, error) {
	snapshot, err := ReadProjectFile(root)
	if err != nil {
		return PatchPlan{}, err
	}
	if requireExpectedRevision && !patch.ExpectedRevisionSet {
		return PatchPlan{}, &FieldError{
			Field:   "expected_revision",
			Message: "expected_revision is required when applying a patch",
		}
	}
	if patch.ExpectedRevisionSet && patch.ExpectedRevision != snapshot.Revision {
		return PatchPlan{}, &RevisionMismatchError{
			Expected: patch.ExpectedRevision,
			Actual:   snapshot.Revision,
		}
	}

	defaults := Defaults()
	defaults.Godot = userSnapshot.User.Godot

	rawFields := make(map[string]json.RawMessage)
	if snapshot.Exists {
		decodedExisting, decodeErr := DecodeProjectBytes(snapshot.Data, defaults)
		if decodeErr != nil {
			return PatchPlan{}, decodeErr
		}
		for key, value := range decodedExisting.RawFields {
			rawFields[key] = slices.Clone(value)
		}
	}

	if err := applyPatchToRawFields(rawFields, patch); err != nil {
		return PatchPlan{}, err
	}

	candidateBytes, err := FormatProjectJSON(rawFields)
	if err != nil {
		return PatchPlan{}, err
	}

	candidateInspection, err := InspectCandidate(candidateBytes, userSnapshot, InvocationOverrides{})
	if err != nil {
		return PatchPlan{}, err
	}

	var (
		shouldWrite  bool
		changed      bool
		nextExists   bool
		nextRevision string
	)
	switch {
	case !snapshot.Exists && len(rawFields) == 0:
		shouldWrite = false
		changed = false
		nextExists = false
		nextRevision = RevisionAbsent
	case snapshot.Exists && bytes.Equal(snapshot.Data, candidateBytes):
		shouldWrite = false
		changed = false
		nextExists = true
		nextRevision = snapshot.Revision
	default:
		shouldWrite = true
		changed = true
		nextExists = true
		nextRevision = Revision(candidateBytes)
	}

	candidateInspection.File = ProjectFileSnapshot{
		Exists:   nextExists,
		Data:     candidateBytes,
		Revision: nextRevision,
		Mode:     snapshot.Mode,
	}

	return PatchPlan{
		PreviousExists:   snapshot.Exists,
		PreviousRevision: snapshot.Revision,
		NextExists:       nextExists,
		NextRevision:     nextRevision,
		Changed:          changed,
		ShouldWrite:      shouldWrite,
		FileMode:         snapshot.Mode,
		CandidateBytes:   candidateBytes,
		Inspection:       candidateInspection,
	}, nil
}

func applyPatchToRawFields(rawFields map[string]json.RawMessage, patch Patch) error {
	for _, key := range patch.Reset {
		switch key {
		case "leak_check.policy":
			if err := resetLeakCheckSubkey(rawFields, "policy"); err != nil {
				return err
			}
		case "leak_check.ignore":
			if err := resetLeakCheckSubkey(rawFields, "ignore"); err != nil {
				return err
			}
		default:
			delete(rawFields, key)
		}
	}

	for _, key := range sortedRawKeys(patch.Set) {
		rawValue := patch.Set[key]
		switch key {
		case "leak_check.policy":
			if err := setLeakCheckSubkey(rawFields, "policy", rawValue); err != nil {
				return err
			}
		case "leak_check.ignore":
			if err := setLeakCheckSubkey(rawFields, "ignore", rawValue); err != nil {
				return err
			}
		default:
			rawFields[key] = slices.Clone(rawValue)
		}
	}
	return nil
}

func resetLeakCheckSubkey(rawFields map[string]json.RawMessage, subkey string) error {
	existingRaw, exists := rawFields["leak_check"]
	if !exists {
		return nil
	}
	leakFields, err := decodeExactObjectFields(existingRaw, "leak_check")
	if err != nil {
		return &FieldError{Field: "leak_check", Err: err}
	}
	delete(leakFields, subkey)
	if len(leakFields) == 0 {
		delete(rawFields, "leak_check")
		return nil
	}
	encoded, err := formatLeakCheckRaw(leakFields)
	if err != nil {
		return err
	}
	rawFields["leak_check"] = encoded
	return nil
}

func setLeakCheckSubkey(rawFields map[string]json.RawMessage, subkey string, value json.RawMessage) error {
	leakFields := make(map[string]json.RawMessage, 2)
	if existingRaw, exists := rawFields["leak_check"]; exists {
		decoded, err := decodeExactObjectFields(existingRaw, "leak_check")
		if err != nil {
			return &FieldError{Field: "leak_check", Err: err}
		}
		leakFields = decoded
	}
	leakFields[subkey] = slices.Clone(bytes.TrimSpace(value))
	encoded, err := formatLeakCheckRaw(leakFields)
	if err != nil {
		return err
	}
	rawFields["leak_check"] = encoded
	return nil
}

func formatLeakCheckRaw(fields map[string]json.RawMessage) (json.RawMessage, error) {
	var buffer bytes.Buffer
	buffer.WriteByte('{')
	first := true
	for _, key := range []string{"policy", "ignore"} {
		rawValue, exists := fields[key]
		if !exists {
			continue
		}
		if !first {
			buffer.WriteByte(',')
		}
		first = false
		encodedKey, err := json.Marshal(key)
		if err != nil {
			return nil, err
		}
		buffer.Write(encodedKey)
		buffer.WriteByte(':')
		buffer.Write(bytes.TrimSpace(rawValue))
	}
	buffer.WriteByte('}')
	return slices.Clone(buffer.Bytes()), nil
}

// FormatProjectJSON renders raw project fields into deterministic 2-space
// indented JSON with a trailing newline and canonical top-level key order
// while preserving untouched nested objects verbatim.
func FormatProjectJSON(rawFields map[string]json.RawMessage) ([]byte, error) {
	if len(rawFields) == 0 {
		return []byte("{}\n"), nil
	}
	orderedKeys := make([]string, 0, len(rawFields))
	known := make(map[string]struct{}, len(CanonicalProjectKeys))
	for _, key := range CanonicalProjectKeys {
		known[key] = struct{}{}
		if _, exists := rawFields[key]; exists {
			orderedKeys = append(orderedKeys, key)
		}
	}
	for key := range rawFields {
		if _, exists := known[key]; !exists {
			return nil, &FieldError{Field: key, Message: fmt.Sprintf("unknown field %q", key)}
		}
	}

	var buffer bytes.Buffer
	buffer.WriteString("{\n")
	for index, key := range orderedKeys {
		if index > 0 {
			buffer.WriteString(",\n")
		}
		encodedKey, err := json.Marshal(key)
		if err != nil {
			return nil, err
		}
		buffer.WriteString("  ")
		buffer.Write(encodedKey)
		buffer.WriteString(": ")
		var indented bytes.Buffer
		if err := json.Indent(&indented, bytes.TrimSpace(rawFields[key]), "  ", "  "); err != nil {
			return nil, &FieldError{Field: key, Err: err}
		}
		buffer.Write(indented.Bytes())
	}
	buffer.WriteString("\n}\n")
	return buffer.Bytes(), nil
}

type patchFileSystem interface {
	stage(directory string, content []byte, mode fs.FileMode) (string, error)
	rename(from string, to string) error
	remove(path string) error
}

type osPatchFileSystem struct{}

func (osPatchFileSystem) stage(directory string, content []byte, mode fs.FileMode) (string, error) {
	file, err := os.CreateTemp(directory, ".gdtest-config-*.tmp")
	if err != nil {
		return "", err
	}
	name := file.Name()
	if err := writeStageFile(file, content, mode); err != nil {
		_ = file.Close()
		_ = os.Remove(name)
		return "", err
	}
	if err := file.Close(); err != nil {
		_ = os.Remove(name)
		return "", err
	}
	return name, nil
}

func writeStageFile(file *os.File, content []byte, mode fs.FileMode) error {
	if _, err := file.Write(content); err != nil {
		return err
	}
	if mode == 0 {
		mode = 0o644
	}
	if err := file.Chmod(mode); err != nil {
		return err
	}
	return file.Sync()
}

func (osPatchFileSystem) rename(from string, to string) error {
	return os.Rename(from, to)
}

func (osPatchFileSystem) remove(path string) error {
	return os.Remove(path)
}

// ApplyPatch validates and atomically applies patch to gdtest.json in root.
// Concurrent edits, unsafe targets, validation failures, and write failures
// leave the original gdtest.json bytes completely untouched.
func ApplyPatch(root string, userSnapshot UserSnapshot, patch Patch) (ApplyResult, error) {
	return applyPatchWithHooks(root, userSnapshot, patch, osPatchFileSystem{}, nil)
}

func applyPatchWithHooks(
	root string,
	userSnapshot UserSnapshot,
	patch Patch,
	files patchFileSystem,
	beforeRename func() error,
) (ApplyResult, error) {
	plan, err := PlanPatch(root, userSnapshot, patch, true)
	if err != nil {
		return ApplyResult{}, err
	}
	if !plan.ShouldWrite {
		return ApplyResult{Plan: plan, Applied: true}, nil
	}

	tempPath, err := files.stage(root, plan.CandidateBytes, plan.FileMode)
	if err != nil {
		return ApplyResult{}, &IOError{Op: "write", Target: Filename, Err: err}
	}

	cleanup := true
	defer func() {
		if cleanup {
			_ = files.remove(tempPath)
		}
	}()

	if beforeRename != nil {
		if hookErr := beforeRename(); hookErr != nil {
			return ApplyResult{}, hookErr
		}
	}

	current, err := ReadProjectFile(root)
	if err != nil {
		return ApplyResult{}, err
	}
	if current.Revision != plan.PreviousRevision {
		return ApplyResult{}, &RevisionMismatchError{
			Expected: plan.PreviousRevision,
			Actual:   current.Revision,
		}
	}

	targetPath := filepath.Join(root, Filename)
	if err := files.rename(tempPath, targetPath); err != nil {
		return ApplyResult{}, &IOError{Op: "write", Target: Filename, Err: err}
	}
	cleanup = false
	return ApplyResult{Plan: plan, Applied: true}, nil
}
