package discovery

import (
	"strings"

	"github.com/cafecito-games/gdparser/ast"
	"github.com/cafecito-games/gdparser/token"
	"github.com/cafecito-games/gdtest/internal/model"
)

type parsedTagComment struct {
	comment *ast.Comment
	tags    []string
}

func isExecutableTestMethod(name string) bool {
	if !strings.HasPrefix(name, "test_") {
		return false
	}
	if strings.HasSuffix(name, "__cases") || strings.HasSuffix(name, "__timeout") {
		return false
	}
	logical := strings.TrimSuffix(name, "__only")
	return logical != "test_"
}

func isTagDirectiveComment(comment *ast.Comment) bool {
	if comment == nil {
		return false
	}
	trimmed := strings.TrimLeft(comment.Text, "#")
	trimmed = strings.TrimLeft(trimmed, " \t")
	if !strings.HasPrefix(trimmed, "@tags") {
		return false
	}
	if len(trimmed) == len("@tags") {
		return true
	}
	next := trimmed[len("@tags")]
	return !isIdentifierContinue(next)
}

func isIdentifierContinue(character byte) bool {
	return (character >= 'a' && character <= 'z') ||
		(character >= 'A' && character <= 'Z') ||
		(character >= '0' && character <= '9') ||
		character == '_'
}

func parseTagDirective(filename string, comment *ast.Comment) ([]string, error) {
	if comment.Documentation || strings.HasPrefix(comment.Text, "##") {
		return nil, staticDiagnosticError(
			filename,
			comment.Span(),
			"@tags directive must use '#' rather than documentation comment '##'",
		)
	}
	body := strings.TrimPrefix(comment.Text, "#")
	body = strings.TrimLeft(body, " \t")
	afterPrefix, hasColon := strings.CutPrefix(body, "@tags:")
	if !hasColon {
		return nil, staticDiagnosticError(
			filename,
			comment.Span(),
			"malformed @tags directive: expected '# @tags: tag1, tag2'",
		)
	}
	content := strings.Trim(afterPrefix, " \t\r")
	if content == "" {
		return nil, staticDiagnosticError(
			filename,
			comment.Span(),
			"@tags directive must declare at least one tag",
		)
	}
	parts := strings.Split(content, ",")
	tags := make([]string, 0, len(parts))
	seen := make(map[string]struct{}, len(parts))
	for _, rawPart := range parts {
		tag := strings.Trim(rawPart, " \t\r")
		if tag == "" {
			return nil, staticDiagnosticError(
				filename,
				comment.Span(),
				"empty tag in @tags directive",
			)
		}
		if err := model.ValidateTag(tag); err != nil {
			return nil, staticDiagnosticError(
				filename,
				comment.Span(),
				"invalid tag in @tags directive: %s",
				err.Error(),
			)
		}
		if _, duplicate := seen[tag]; duplicate {
			return nil, staticDiagnosticError(
				filename,
				comment.Span(),
				"duplicate tag %q in @tags directive",
				tag,
			)
		}
		seen[tag] = struct{}{}
		tags = append(tags, tag)
	}
	return tags, nil
}

func extractStaticTags(
	filename string,
	tree *ast.File,
	enforceContracts bool,
) ([]string, map[string][]string, error) {
	var fileTags []string
	fileSeen := make(map[string]struct{})
	methodTags := make(map[string][]string)
	attached := make(map[*ast.Comment]struct{})
	var pending []parsedTagComment

	appendScopedTags := func(
		target *[]string,
		seen map[string]struct{},
		entries []parsedTagComment,
	) error {
		for _, entry := range entries {
			for _, tag := range entry.tags {
				if _, duplicate := seen[tag]; duplicate {
					if enforceContracts {
						return staticDiagnosticError(
							filename,
							entry.comment.Span(),
							"duplicate tag %q in @tags directive",
							tag,
						)
					}
					continue
				}
				seen[tag] = struct{}{}
				*target = append(*target, tag)
				if len(*target) > model.MaxTagsPerScope && enforceContracts {
					return staticDiagnosticError(
						filename,
						entry.comment.Span(),
						"declared tag count exceeds maximum %d",
						model.MaxTagsPerScope,
					)
				}
			}
		}
		return nil
	}

	rejectPending := func(message string) error {
		if len(pending) == 0 {
			return nil
		}
		firstSpan := pending[0].comment.Span()
		pending = nil
		if enforceContracts {
			return staticDiagnosticError(filename, firstSpan, "%s", message)
		}
		return nil
	}

	for _, statement := range tree.Statements {
		trivia := ast.TriviaOf(statement)
		if trivia != nil && trivia.BlankLinesBefore > 0 && len(pending) > 0 {
			if err := rejectPending("detached @tags directive must immediately precede class_name, extends, or a test_* method"); err != nil {
				return nil, nil, err
			}
		}
		switch node := statement.(type) {
		case *ast.Comment:
			if !isTagDirectiveComment(node) {
				continue
			}
			attached[node] = struct{}{}
			parsed, err := parseTagDirective(filename, node)
			if err != nil {
				if enforceContracts {
					return nil, nil, err
				}
				continue
			}
			pending = append(pending, parsedTagComment{comment: node, tags: parsed})
		case *ast.Annotation:
			continue
		case *ast.Directive:
			if node.Name == "class_name" || node.Name == "extends" {
				if len(pending) > 0 {
					if err := appendScopedTags(&fileTags, fileSeen, pending); err != nil {
						return nil, nil, err
					}
					pending = nil
				}
				continue
			}
			if err := rejectPending("@tags directive may only precede class_name, extends, or a test_* method"); err != nil {
				return nil, nil, err
			}
		case *ast.FunctionDeclaration:
			if len(pending) == 0 {
				continue
			}
			if hasBlankLineInsideFunctionHeader(node) {
				if err := rejectPending("detached @tags directive must immediately precede class_name, extends, or a test_* method"); err != nil {
					return nil, nil, err
				}
				continue
			}
			if !isExecutableTestMethod(node.Name) {
				if err := rejectPending("@tags directive may only precede class_name, extends, or a test_* method"); err != nil {
					return nil, nil, err
				}
				continue
			}
			methodSeen := make(map[string]struct{})
			var tags []string
			if err := appendScopedTags(&tags, methodSeen, pending); err != nil {
				return nil, nil, err
			}
			methodTags[node.Name] = tags
			pending = nil
		default:
			if err := rejectPending("@tags directive may only precede class_name, extends, or a test_* method"); err != nil {
				return nil, nil, err
			}
		}
	}

	if err := rejectPending("@tags directive must immediately precede class_name, extends, or a test_* method"); err != nil {
		return nil, nil, err
	}

	if enforceContracts {
		var misplaced *ast.Comment
		ast.Inspect(tree, func(node ast.Node) bool {
			if misplaced != nil {
				return false
			}
			comment, ok := node.(*ast.Comment)
			if !ok {
				return true
			}
			if _, isAttached := attached[comment]; isAttached {
				return true
			}
			if isTagDirectiveComment(comment) {
				misplaced = comment
				return false
			}
			return true
		})
		if misplaced != nil {
			return nil, nil, staticDiagnosticError(
				filename,
				misplaced.Span(),
				"misplaced @tags directive: @tags comments are only allowed immediately before top-level class_name, extends, or test_* methods",
			)
		}
	}

	return fileTags, methodTags, nil
}

func hasBlankLineInsideFunctionHeader(function *ast.FunctionDeclaration) bool {
	if len(function.Annotations) == 0 {
		return false
	}
	previousEnd := function.Annotations[0].Span().End.Line
	for index := 1; index < len(function.Annotations); index++ {
		currentStart := function.Annotations[index].Span().Start.Line
		if previousEnd > 0 && currentStart > previousEnd+1 {
			return true
		}
		previousEnd = function.Annotations[index].Span().End.Line
	}
	targetLine := firstPositiveLine(function.StaticSpan, function.KeywordSpan, function.NameSpan)
	return previousEnd > 0 && targetLine > previousEnd+1
}

func firstPositiveLine(spans ...token.Span) int {
	for _, span := range spans {
		if span.Start.Line > 0 {
			return span.Start.Line
		}
	}
	return 0
}
