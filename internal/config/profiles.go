package config

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"slices"
	"sort"
	"strings"

	"github.com/cafecito-games/gdtest/internal/model"
)

// Profiles maps exact profile names to strict selection-only profile definitions.
type Profiles map[string]Profile

// Profile defines a reusable named test selection in gdtest.json.
type Profile struct {
	Description string   `json:"description,omitempty"`
	Selectors   []string `json:"selectors,omitempty"`
	Suites      []string `json:"suites,omitempty"`
	SuiteIDs    []string `json:"suite_ids,omitempty"`
	Name        string   `json:"name,omitempty"`
	Tags        []string `json:"tags,omitempty"`
	ExcludeTags []string `json:"exclude_tags,omitempty"`
	TagMatch    string   `json:"tag_match,omitempty"`
}

// EffectiveTagMatch returns the profile's tag match mode, defaulting to "any".
func (p Profile) EffectiveTagMatch() string {
	if p.TagMatch == "" {
		return string(model.TagMatchAny)
	}
	return p.TagMatch
}

// ToModelSelection converts the profile into its normalized backend-neutral model.
func (p Profile) ToModelSelection() model.ProfileSelection {
	return model.ProfileSelection{
		Selectors:   slices.Clone(p.Selectors),
		Suites:      slices.Clone(p.Suites),
		SuiteIDs:    slices.Clone(p.SuiteIDs),
		Name:        p.Name,
		Tags:        slices.Clone(p.Tags),
		ExcludeTags: slices.Clone(p.ExcludeTags),
		TagMatch:    p.EffectiveTagMatch(),
	}
}

// Fingerprint returns a path-neutral SHA-256 digest of the named profile's
// canonical definition.
func (p Profile) Fingerprint(name string) (string, error) {
	payload, err := json.Marshal(model.ProfileSummary{
		Name:        name,
		Description: p.Description,
		Selection:   p.ToModelSelection(),
	})
	if err != nil {
		return "", fmt.Errorf("encode profile %q fingerprint: %w", name, err)
	}
	digest := sha256.Sum256(payload)
	return hex.EncodeToString(digest[:]), nil
}

// Validate checks the profile's name, description, and selection fields.
func (p Profile) Validate(name string) error {
	if err := model.ValidateProfileName(name); err != nil {
		return fmt.Errorf("profiles[%q]: %w", name, err)
	}
	prefix := fmt.Sprintf("profiles[%q]", name)
	if err := model.ValidateProfileDescription(p.Description); err != nil {
		return fmt.Errorf("%s: %w", prefix, err)
	}
	if p.TagMatch != "" {
		if _, err := model.ParseTagMatchMode(p.TagMatch); err != nil {
			return fmt.Errorf("%s.tag_match: %w", prefix, err)
		}
	}
	return p.ToModelSelection().Validate(prefix)
}

// UnmarshalJSON strictly decodes the profiles map, rejecting null, non-objects,
// duplicate profile names, invalid profile names, unknown fields, and wrong types.
func (p *Profiles) UnmarshalJSON(data []byte) error {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || trimmed[0] != '{' {
		return errors.New("profiles must be an object")
	}
	if err := rejectDuplicateJSONKeysAt(trimmed, "profiles"); err != nil {
		return err
	}
	var rawProfiles map[string]json.RawMessage
	if err := json.Unmarshal(trimmed, &rawProfiles); err != nil {
		return fmt.Errorf("profiles: %w", err)
	}
	if len(rawProfiles) > model.MaxProfiles {
		return fmt.Errorf("profiles: count %d exceeds maximum %d", len(rawProfiles), model.MaxProfiles)
	}
	names := make([]string, 0, len(rawProfiles))
	for name := range rawProfiles {
		names = append(names, name)
	}
	sort.Strings(names)
	decoded := make(Profiles, len(rawProfiles))
	for _, name := range names {
		if err := model.ValidateProfileName(name); err != nil {
			return fmt.Errorf("profiles[%q]: %w", name, err)
		}
		profile, err := decodeProfile(fmt.Sprintf("profiles[%q]", name), rawProfiles[name])
		if err != nil {
			return err
		}
		decoded[name] = profile
	}
	*p = decoded
	return nil
}

// UnmarshalJSON strictly decodes one profile object.
func (p *Profile) UnmarshalJSON(data []byte) error {
	if err := rejectDuplicateJSONKeysAt(data, "profile"); err != nil {
		return err
	}
	decoded, err := decodeProfile("profile", data)
	if err != nil {
		return err
	}
	*p = decoded
	return nil
}

func decodeProfile(prefix string, data []byte) (Profile, error) {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || trimmed[0] != '{' {
		return Profile{}, fmt.Errorf("%s must be an object", prefix)
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(trimmed, &fields); err != nil {
		return Profile{}, fmt.Errorf("%s: %w", prefix, err)
	}
	keys := make([]string, 0, len(fields))
	for key := range fields {
		keys = append(keys, key)
	}
	sort.Strings(keys)

	profile := Profile{TagMatch: string(model.TagMatchAny)}
	for _, key := range keys {
		rawValue := fields[key]
		switch key {
		case "description":
			value, err := decodeStrictString(prefix+".description", rawValue)
			if err != nil {
				return Profile{}, err
			}
			profile.Description = value
		case "selectors":
			values, err := decodeStrictStringSlice(prefix+".selectors", rawValue)
			if err != nil {
				return Profile{}, err
			}
			profile.Selectors = values
		case "suites":
			values, err := decodeStrictStringSlice(prefix+".suites", rawValue)
			if err != nil {
				return Profile{}, err
			}
			profile.Suites = values
		case "suite_ids":
			values, err := decodeStrictStringSlice(prefix+".suite_ids", rawValue)
			if err != nil {
				return Profile{}, err
			}
			profile.SuiteIDs = values
		case "name":
			value, err := decodeStrictString(prefix+".name", rawValue)
			if err != nil {
				return Profile{}, err
			}
			profile.Name = value
		case "tags":
			values, err := decodeStrictStringSlice(prefix+".tags", rawValue)
			if err != nil {
				return Profile{}, err
			}
			profile.Tags = values
		case "exclude_tags":
			values, err := decodeStrictStringSlice(prefix+".exclude_tags", rawValue)
			if err != nil {
				return Profile{}, err
			}
			profile.ExcludeTags = values
		case "tag_match":
			value, err := decodeStrictString(prefix+".tag_match", rawValue)
			if err != nil {
				return Profile{}, err
			}
			if _, err := model.ParseTagMatchMode(value); err != nil {
				return Profile{}, fmt.Errorf("%s.tag_match: %w", prefix, err)
			}
			profile.TagMatch = value
		default:
			return Profile{}, fmt.Errorf("%s: unknown field %q", prefix, key)
		}
	}
	return profile, nil
}

func decodeStrictString(field string, data []byte) (string, error) {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) {
		return "", fmt.Errorf("%s must be a string", field)
	}
	var value string
	if err := json.Unmarshal(trimmed, &value); err != nil {
		return "", fmt.Errorf("%s must be a string", field)
	}
	return value, nil
}

func decodeStrictStringSlice(field string, data []byte) ([]string, error) {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) || trimmed[0] != '[' {
		return nil, fmt.Errorf("%s must be an array", field)
	}
	var rawEntries []*string
	if err := json.Unmarshal(trimmed, &rawEntries); err != nil {
		return nil, fmt.Errorf("%s must be an array of strings", field)
	}
	values := make([]string, len(rawEntries))
	for index, entry := range rawEntries {
		if entry == nil {
			return nil, fmt.Errorf("%s[%d]: must be a string", field, index)
		}
		values[index] = *entry
	}
	return values, nil
}

func validateProfiles(profiles Profiles) error {
	if len(profiles) > model.MaxProfiles {
		return fmt.Errorf("profiles: count %d exceeds maximum %d", len(profiles), model.MaxProfiles)
	}
	names := make([]string, 0, len(profiles))
	for name := range profiles {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		if err := profiles[name].Validate(name); err != nil {
			return err
		}
	}
	return nil
}

// ProfileNames returns all configured profile names in deterministic sorted order.
func (c Project) ProfileNames() []string {
	if len(c.Profiles) == 0 {
		return nil
	}
	names := make([]string, 0, len(c.Profiles))
	for name := range c.Profiles {
		names = append(names, name)
	}
	sort.Strings(names)
	return names
}

// ProfileSummaries returns all configured profiles in deterministic sorted order
// as backend-neutral summaries for machine-readable enumeration.
func (c Project) ProfileSummaries() []model.ProfileSummary {
	names := c.ProfileNames()
	summaries := make([]model.ProfileSummary, 0, len(names))
	for _, name := range names {
		profile := c.Profiles[name]
		summaries = append(summaries, model.ProfileSummary{
			Name:        name,
			Description: profile.Description,
			Selection:   profile.ToModelSelection(),
		})
	}
	return summaries
}

// ResolveProfile looks up one named profile fail-closed, listing available
// profile names when the requested name is unknown.
func (c Project) ResolveProfile(name string) (Profile, error) {
	if name == "" {
		return Profile{}, errors.New("profile name must not be empty")
	}
	profile, exists := c.Profiles[name]
	if !exists {
		available := c.ProfileNames()
		if len(available) == 0 {
			return Profile{}, fmt.Errorf("unknown profile %q; no profiles are defined in %s", name, Filename)
		}
		quoted := make([]string, len(available))
		for index, candidate := range available {
			quoted[index] = fmt.Sprintf("%q", candidate)
		}
		return Profile{}, fmt.Errorf("unknown profile %q; available profiles: %s", name, strings.Join(quoted, ", "))
	}
	return profile, nil
}

// ConfigFingerprint returns a deterministic SHA-256 hex digest of the canonical
// project configuration without absolute worktree paths.
func (c Project) ConfigFingerprint() (string, error) {
	payload, err := json.Marshal(c)
	if err != nil {
		return "", fmt.Errorf("encode project configuration fingerprint: %w", err)
	}
	digest := sha256.Sum256(payload)
	return hex.EncodeToString(digest[:]), nil
}

const maxConfigJSONNesting = 64

func rejectDuplicateJSONKeys(data []byte) error {
	return rejectDuplicateJSONKeysAt(data, "")
}

func rejectDuplicateJSONKeysAt(data []byte, rootPath string) error {
	decoder := json.NewDecoder(bytes.NewReader(data))
	token, err := decoder.Token()
	if err != nil {
		if errors.Is(err, io.EOF) {
			return nil
		}
		return err
	}
	return checkJSONValueForDuplicateKeys(decoder, token, rootPath, 0)
}

func checkJSONValueForDuplicateKeys(
	decoder *json.Decoder,
	firstToken json.Token,
	currentPath string,
	depth int,
) error {
	if depth > maxConfigJSONNesting {
		return fmt.Errorf("JSON nesting exceeds maximum %d", maxConfigJSONNesting)
	}
	delimiter, ok := firstToken.(json.Delim)
	if !ok {
		return nil
	}
	switch delimiter {
	case '{':
		seen := make(map[string]struct{})
		for decoder.More() {
			keyToken, err := decoder.Token()
			if err != nil {
				return err
			}
			key, ok := keyToken.(string)
			if !ok {
				return fmt.Errorf("expected object key string, got %T", keyToken)
			}
			if _, duplicate := seen[key]; duplicate {
				fieldPath := joinJSONFieldPath(currentPath, key)
				if currentPath == "" {
					return &FieldError{
						Field:   fieldPath,
						Message: fmt.Sprintf("duplicate key %q", key),
					}
				}
				return &FieldError{
					Field:   fieldPath,
					Message: fmt.Sprintf("%s: duplicate key %q", currentPath, key),
				}
			}
			seen[key] = struct{}{}
			valueToken, err := decoder.Token()
			if err != nil {
				return err
			}
			childPath := joinJSONFieldPath(currentPath, key)
			if err := checkJSONValueForDuplicateKeys(decoder, valueToken, childPath, depth+1); err != nil {
				return err
			}
		}
		_, err := decoder.Token()
		return err
	case '[':
		index := 0
		for decoder.More() {
			valueToken, err := decoder.Token()
			if err != nil {
				return err
			}
			childPath := fmt.Sprintf("%s[%d]", currentPath, index)
			if err := checkJSONValueForDuplicateKeys(decoder, valueToken, childPath, depth+1); err != nil {
				return err
			}
			index++
		}
		_, err := decoder.Token()
		return err
	default:
		return nil
	}
}

func joinJSONFieldPath(parent string, key string) string {
	if parent == "" {
		return key
	}
	if parent == "profiles" {
		return fmt.Sprintf("profiles[%q]", key)
	}
	return parent + "." + key
}
