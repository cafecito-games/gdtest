package model

import "fmt"

// Bounds on declared and inherited test tags keep manifests and list output finite.
const (
	MaxTagLength    = 64
	MaxTagsPerScope = 64
)

// ValidateTag enforces the canonical lowercase ASCII tag token grammar:
// starts and ends with [a-z0-9], with optional internal [a-z0-9._:/-] characters.
func ValidateTag(tag string) error {
	if tag == "" {
		return fmt.Errorf("tag must not be empty")
	}
	if len(tag) > MaxTagLength {
		return fmt.Errorf("tag %q length %d exceeds maximum %d bytes", tag, len(tag), MaxTagLength)
	}
	for index := 0; index < len(tag); index++ {
		character := tag[index]
		if character >= 'A' && character <= 'Z' {
			return fmt.Errorf("tag %q must use lowercase ASCII characters", tag)
		}
		if character <= 0x20 || character >= 0x7f {
			return fmt.Errorf("tag %q must not contain whitespace, control, or non-ASCII characters", tag)
		}
		if !isTagCharacter(character) {
			return fmt.Errorf("tag %q contains unsupported character %q", tag, rune(character))
		}
	}
	if !isTagAlphanumeric(tag[0]) || !isTagAlphanumeric(tag[len(tag)-1]) {
		return fmt.Errorf("tag %q must begin and end with a lowercase ASCII letter or digit", tag)
	}
	return nil
}

// ValidateTags validates a tag list for token validity, duplicates, and bounds.
func ValidateTags(tags []string) error {
	if len(tags) > MaxTagsPerScope {
		return fmt.Errorf("tag count %d exceeds maximum %d", len(tags), MaxTagsPerScope)
	}
	seen := make(map[string]int, len(tags))
	for index, tag := range tags {
		if err := ValidateTag(tag); err != nil {
			return fmt.Errorf("tags[%d]: %w", index, err)
		}
		if first, exists := seen[tag]; exists {
			return fmt.Errorf("tags[%d]: %q duplicates tags[%d]", index, tag, first)
		}
		seen[tag] = index
	}
	return nil
}

// MergeTags combines tag slices in inheritance order (outermost to innermost),
// validating every tag and deduplicating while preserving first-seen order.
func MergeTags(groups ...[]string) ([]string, error) {
	seen := make(map[string]struct{})
	var merged []string
	for _, group := range groups {
		for _, tag := range group {
			if err := ValidateTag(tag); err != nil {
				return nil, err
			}
			if _, exists := seen[tag]; exists {
				continue
			}
			seen[tag] = struct{}{}
			merged = append(merged, tag)
			if len(merged) > MaxTagsPerScope {
				return nil, fmt.Errorf("effective tag count exceeds maximum %d", MaxTagsPerScope)
			}
		}
	}
	return merged, nil
}

func isTagAlphanumeric(character byte) bool {
	return (character >= 'a' && character <= 'z') || (character >= '0' && character <= '9')
}

func isTagCharacter(character byte) bool {
	if isTagAlphanumeric(character) {
		return true
	}
	switch character {
	case '-', '_', '.', '/', ':':
		return true
	default:
		return false
	}
}
