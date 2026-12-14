package selection

import (
	"fmt"
	"slices"

	"github.com/cafecito-games/gdtest/internal/model"
)

// TagMatchMode controls how multiple --tag inclusion terms combine.
type TagMatchMode string

const (
	// TagMatchAny selects cases matching at least one included tag.
	TagMatchAny TagMatchMode = "any"
	// TagMatchAll selects cases matching every included tag.
	TagMatchAll TagMatchMode = "all"
)

// TagFilter is a validated, deduplicated tag inclusion and exclusion predicate
// shared across list, run, and watch.
type TagFilter struct {
	Include   []string
	Exclude   []string
	MatchMode TagMatchMode

	includeSet map[string]struct{}
	excludeSet map[string]struct{}
}

// ParseTagMatchMode validates one explicit --tag-match value.
func ParseTagMatchMode(raw string) (TagMatchMode, error) {
	switch TagMatchMode(raw) {
	case TagMatchAny:
		return TagMatchAny, nil
	case TagMatchAll:
		return TagMatchAll, nil
	default:
		return "", &UsageError{
			Message: fmt.Sprintf("invalid tag match mode %q: must be %q or %q", raw, TagMatchAny, TagMatchAll),
		}
	}
}

// ParseTagFilter validates and deduplicates repeated --tag and --exclude-tag
// tokens along with an explicit --tag-match mode using model.ValidateTag.
func ParseTagFilter(include []string, exclude []string, matchMode string) (TagFilter, error) {
	parsedMode, err := ParseTagMatchMode(matchMode)
	if err != nil {
		return TagFilter{}, err
	}
	normalizedInclude, includeSet, err := normalizeFilterTags("--tag", include)
	if err != nil {
		return TagFilter{}, err
	}
	normalizedExclude, excludeSet, err := normalizeFilterTags("--exclude-tag", exclude)
	if err != nil {
		return TagFilter{}, err
	}
	return TagFilter{
		Include:    normalizedInclude,
		Exclude:    normalizedExclude,
		MatchMode:  parsedMode,
		includeSet: includeSet,
		excludeSet: excludeSet,
	}, nil
}

// ValidateTagFilter validates --tag, --exclude-tag, and --tag-match CLI inputs
// before discovery or affected-path short-circuits.
func ValidateTagFilter(include []string, exclude []string, matchMode string) error {
	_, err := ParseTagFilter(include, exclude, matchMode)
	return err
}

// Active reports whether any inclusion or exclusion tag term is configured.
func (filter TagFilter) Active() bool {
	return len(filter.Include) > 0 || len(filter.Exclude) > 0
}

// Matches reports whether a case carrying the given effective tags satisfies
// this filter. Exclusion always takes precedence over inclusion.
func (filter TagFilter) Matches(caseTags []string) bool {
	if len(filter.excludeSet) > 0 {
		for _, tag := range caseTags {
			if _, excluded := filter.excludeSet[tag]; excluded {
				return false
			}
		}
	}
	if len(filter.Include) == 0 {
		return true
	}
	if filter.MatchMode == TagMatchAll {
		if len(caseTags) < len(filter.Include) {
			return false
		}
		for _, required := range filter.Include {
			if !slices.Contains(caseTags, required) {
				return false
			}
		}
		return true
	}
	for _, tag := range caseTags {
		if _, matched := filter.includeSet[tag]; matched {
			return true
		}
	}
	return false
}

func normalizeFilterTags(flagName string, rawTags []string) ([]string, map[string]struct{}, error) {
	if len(rawTags) == 0 {
		return nil, nil, nil
	}
	seen := make(map[string]struct{}, len(rawTags))
	deduplicated := make([]string, 0, len(rawTags))
	for _, rawTag := range rawTags {
		if err := model.ValidateTag(rawTag); err != nil {
			return nil, nil, &UsageError{
				Message: fmt.Sprintf("invalid %s value %q: %v", flagName, rawTag, err),
			}
		}
		if _, exists := seen[rawTag]; exists {
			continue
		}
		seen[rawTag] = struct{}{}
		deduplicated = append(deduplicated, rawTag)
	}
	return deduplicated, seen, nil
}
