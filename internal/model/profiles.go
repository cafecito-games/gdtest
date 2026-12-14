package model

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"
)

// ProfilesSchemaVersion is the public schema version for `gdtest profiles --json`.
const ProfilesSchemaVersion = 1

// Profile and profile enumeration bounds keep configuration and machine output finite.
const (
	MaxProfileNameLength        = 128
	MaxProfileDescriptionLength = 512
	MaxProfiles                 = 256
	ProfilesMaxDocumentBytes    = 4 << 20
	ProfilesMaxJSONNesting      = 32
)

// ProfilesStatus values distinguish valid profile enumeration from configuration failure.
const (
	ProfilesStatusOK    = "ok"
	ProfilesStatusError = "error"
)

// ProfilesDocument is the versioned, bounded, backend-neutral output of `gdtest profiles --json`.
type ProfilesDocument struct {
	SchemaVersion     int              `json:"schema_version"`
	Status            string           `json:"status"`
	ConfigFingerprint string           `json:"config_fingerprint,omitempty"`
	Profiles          []ProfileSummary `json:"profiles"`
	Diagnostics       []ListDiagnostic `json:"diagnostics,omitempty"`
	Metadata          map[string]any   `json:"metadata,omitempty"`
}

// ProfileSummary describes one validated named profile in deterministic sorted name order.
type ProfileSummary struct {
	Name        string           `json:"name"`
	Description string           `json:"description,omitempty"`
	Selection   ProfileSelection `json:"selection"`
}

// ProfileSelection holds the normalized, backend-neutral selection fields of one saved profile.
type ProfileSelection struct {
	Selectors   []string `json:"selectors,omitempty"`
	Suites      []string `json:"suites,omitempty"`
	SuiteIDs    []string `json:"suite_ids,omitempty"`
	Name        string   `json:"name,omitempty"`
	Tags        []string `json:"tags,omitempty"`
	ExcludeTags []string `json:"exclude_tags,omitempty"`
	TagMatch    string   `json:"tag_match"`
}

// ValidateProfileName enforces the profile name contract: non-empty UTF-8,
// spaces allowed internally, no leading/trailing whitespace, no control or
// non-space whitespace characters, and bounded byte length.
func ValidateProfileName(name string) error {
	if name == "" {
		return errors.New("profile name must not be empty")
	}
	if !utf8.ValidString(name) {
		return fmt.Errorf("profile name %q must be valid UTF-8", name)
	}
	if len(name) > MaxProfileNameLength {
		return fmt.Errorf("profile name %q length %d exceeds maximum %d bytes", name, len(name), MaxProfileNameLength)
	}
	if strings.TrimSpace(name) != name {
		return fmt.Errorf("profile name %q must not begin or end with whitespace", name)
	}
	for _, character := range name {
		if unicode.IsControl(character) || (unicode.IsSpace(character) && character != ' ') {
			return fmt.Errorf("profile name %q must not contain control characters or non-space whitespace", name)
		}
	}
	return nil
}

// ValidateProfileDescription enforces safe single-line text bounds on an optional profile description.
func ValidateProfileDescription(description string) error {
	if description == "" {
		return nil
	}
	if !utf8.ValidString(description) {
		return errors.New("description must be valid UTF-8")
	}
	if len(description) > MaxProfileDescriptionLength {
		return fmt.Errorf("description length %d exceeds maximum %d bytes", len(description), MaxProfileDescriptionLength)
	}
	if strings.ContainsFunc(description, unicode.IsControl) {
		return errors.New("description must not contain control characters")
	}
	return nil
}

// Normalized returns a defensive copy with TagMatch defaulted to "any".
func (s ProfileSelection) Normalized() ProfileSelection {
	tagMatch := s.TagMatch
	if tagMatch == "" {
		tagMatch = string(TagMatchAny)
	}
	return ProfileSelection{
		Selectors:   slices.Clone(s.Selectors),
		Suites:      slices.Clone(s.Suites),
		SuiteIDs:    slices.Clone(s.SuiteIDs),
		Name:        s.Name,
		Tags:        slices.Clone(s.Tags),
		ExcludeTags: slices.Clone(s.ExcludeTags),
		TagMatch:    tagMatch,
	}
}

// Validate checks every selection field in the profile using the shared CLI rules.
func (s ProfileSelection) Validate(prefix string) error {
	for index, selector := range s.Selectors {
		if _, err := ParseSelector(selector); err != nil {
			return fmt.Errorf("%s.selectors[%d]: %w", prefix, index, err)
		}
	}
	for index, suite := range s.Suites {
		if _, err := ParseSuiteDisplayPath(suite); err != nil {
			return fmt.Errorf("%s.suites[%d]: %w", prefix, index, err)
		}
	}
	for index, suiteID := range s.SuiteIDs {
		if _, err := ParseSuiteID(suiteID); err != nil {
			return fmt.Errorf("%s.suite_ids[%d]: %w", prefix, index, err)
		}
	}
	if s.Name != "" {
		if !utf8.ValidString(s.Name) {
			return fmt.Errorf("%s.name: must be valid UTF-8", prefix)
		}
		if strings.ContainsFunc(s.Name, unicode.IsControl) {
			return fmt.Errorf("%s.name: must not contain control characters", prefix)
		}
	}
	if err := ValidateTags(s.Tags); err != nil {
		return fmt.Errorf("%s.%w", prefix, err)
	}
	if err := validateExcludeTags(prefix, s.ExcludeTags); err != nil {
		return err
	}
	tagMatch := s.TagMatch
	if tagMatch == "" {
		tagMatch = string(TagMatchAny)
	}
	if _, err := ParseTagMatchMode(tagMatch); err != nil {
		return fmt.Errorf("%s.tag_match: %w", prefix, err)
	}
	return nil
}

func validateExcludeTags(prefix string, tags []string) error {
	if len(tags) > MaxTagsPerScope {
		return fmt.Errorf("%s.exclude_tags: tag count %d exceeds maximum %d", prefix, len(tags), MaxTagsPerScope)
	}
	seen := make(map[string]int, len(tags))
	for index, tag := range tags {
		if err := ValidateTag(tag); err != nil {
			return fmt.Errorf("%s.exclude_tags[%d]: %w", prefix, index, err)
		}
		if first, exists := seen[tag]; exists {
			return fmt.Errorf("%s.exclude_tags[%d]: %q duplicates exclude_tags[%d]", prefix, index, tag, first)
		}
		seen[tag] = index
	}
	return nil
}

// NewProfilesErrorDocument builds a fail-closed error document carrying bounded
// diagnostics and an explicit empty profiles slice.
func NewProfilesErrorDocument(diagnostics []ListDiagnostic) ProfilesDocument {
	errorList := NewListErrorDocument(0, "", diagnostics)
	return ProfilesDocument{
		SchemaVersion: ProfilesSchemaVersion,
		Status:        ProfilesStatusError,
		Profiles:      []ProfileSummary{},
		Diagnostics:   errorList.Diagnostics,
	}
}

// EncodeProfiles validates document and encodes canonical, bounded JSON terminated by a newline.
func EncodeProfiles(document ProfilesDocument) ([]byte, error) {
	if document.Profiles == nil {
		document.Profiles = []ProfileSummary{}
	} else {
		copied := make([]ProfileSummary, len(document.Profiles))
		for index, profile := range document.Profiles {
			copied[index] = ProfileSummary{
				Name:        profile.Name,
				Description: profile.Description,
				Selection:   profile.Selection.Normalized(),
			}
		}
		document.Profiles = copied
	}
	if err := document.Validate(); err != nil {
		return nil, err
	}
	var buffer bytes.Buffer
	encoder := json.NewEncoder(&buffer)
	encoder.SetEscapeHTML(false)
	if err := encoder.Encode(document); err != nil {
		return nil, fmt.Errorf("encode profiles document: %w", err)
	}
	data := buffer.Bytes()
	if len(data) > ProfilesMaxDocumentBytes {
		return nil, fmt.Errorf("profiles output %d bytes exceeds maximum %d bytes", len(data), ProfilesMaxDocumentBytes)
	}
	if depth := listJSONNesting(data); depth > ProfilesMaxJSONNesting {
		return nil, fmt.Errorf("profiles output JSON nesting %d exceeds maximum %d", depth, ProfilesMaxJSONNesting)
	}
	return data, nil
}

// DecodeProfiles strictly validates and decodes a bounded v1 `gdtest profiles --json` payload.
func DecodeProfiles(data []byte) (ProfilesDocument, error) {
	if len(data) == 0 {
		return ProfilesDocument{}, errors.New("decode profiles document: empty input")
	}
	if len(data) > ProfilesMaxDocumentBytes {
		return ProfilesDocument{}, fmt.Errorf("decode profiles document: payload %d bytes exceeds maximum %d bytes", len(data), ProfilesMaxDocumentBytes)
	}
	if depth := listJSONNesting(data); depth > ProfilesMaxJSONNesting {
		return ProfilesDocument{}, fmt.Errorf("decode profiles document: JSON nesting %d exceeds maximum %d", depth, ProfilesMaxJSONNesting)
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	var document ProfilesDocument
	if err := decoder.Decode(&document); err != nil {
		return ProfilesDocument{}, fmt.Errorf("decode profiles document: %w", err)
	}
	var trailing any
	if err := decoder.Decode(&trailing); !errors.Is(err, io.EOF) {
		return ProfilesDocument{}, errors.New("decode profiles document: unexpected trailing content")
	}
	if err := document.Validate(); err != nil {
		return ProfilesDocument{}, err
	}
	return document, nil
}

// Validate enforces the fail-closed schema, ordering, uniqueness, and bound contracts.
func (d ProfilesDocument) Validate() error {
	if d.SchemaVersion != ProfilesSchemaVersion {
		return fmt.Errorf("profiles schema version %d is unsupported; expected %d", d.SchemaVersion, ProfilesSchemaVersion)
	}
	if d.Profiles == nil {
		return errors.New("profiles document must include a profiles array")
	}
	switch d.Status {
	case ProfilesStatusOK:
		if len(d.Diagnostics) > 0 {
			return errors.New("profiles document with status ok must not include diagnostics")
		}
		if strings.TrimSpace(d.ConfigFingerprint) == "" {
			return errors.New("profiles document with status ok requires a config fingerprint")
		}
	case ProfilesStatusError:
		if len(d.Profiles) > 0 {
			return errors.New("profiles document with status error must not publish profiles")
		}
		if len(d.Diagnostics) == 0 {
			return errors.New("profiles document with status error requires at least one diagnostic")
		}
		if len(d.Diagnostics) > ListMaxDiagnostics {
			return fmt.Errorf("profiles document has %d diagnostics, exceeding maximum %d", len(d.Diagnostics), ListMaxDiagnostics)
		}
	default:
		return fmt.Errorf("profiles document status %q must be %q or %q", d.Status, ProfilesStatusOK, ProfilesStatusError)
	}
	if len(d.Profiles) > MaxProfiles {
		return fmt.Errorf("profiles document has %d profiles, exceeding maximum %d", len(d.Profiles), MaxProfiles)
	}
	seen := make(map[string]struct{}, len(d.Profiles))
	for index, profile := range d.Profiles {
		if err := ValidateProfileName(profile.Name); err != nil {
			return fmt.Errorf("profiles[%d]: %w", index, err)
		}
		if _, duplicate := seen[profile.Name]; duplicate {
			return fmt.Errorf("profiles[%d]: duplicate profile name %q", index, profile.Name)
		}
		if index > 0 && d.Profiles[index-1].Name > profile.Name {
			return fmt.Errorf("profiles[%d]: %q is out of sorted order after %q", index, profile.Name, d.Profiles[index-1].Name)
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
	for index, diagnostic := range d.Diagnostics {
		if err := validateListDiagnostic(index, diagnostic); err != nil {
			return err
		}
	}
	return nil
}
