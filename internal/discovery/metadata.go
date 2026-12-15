package discovery

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"path"
	"slices"
	"sort"
	"strings"

	"github.com/cafecito-games/gdparser/ast"
	"github.com/cafecito-games/gdparser/token"
	"github.com/cafecito-games/gdtest/internal/dependency"
	"github.com/cafecito-games/gdtest/internal/model"
)

// Location identifies a declaration without embedding an absolute worktree path.
// Line and column coordinates are 1-based; end coordinates, when positive,
// record the half-open [start, end) token span from gdparser.
type Location struct {
	Path      string `json:"path"`
	Line      int    `json:"line"`
	Column    int    `json:"column"`
	EndLine   int    `json:"end_line,omitempty"`
	EndColumn int    `json:"end_column,omitempty"`
}

// Symbol describes a source-ordered method or hook.
type Symbol struct {
	Name            string    `json:"name"`
	Location        Location  `json:"location"`
	DeclarationSpan *Location `json:"declaration_span,omitempty"`
	Tags            []string  `json:"tags,omitempty"`
}

// Provider describes a reserved parameter provider.
type Provider struct {
	Name       string   `json:"name"`
	TestMethod string   `json:"test_method"`
	ReturnType string   `json:"return_type,omitempty"`
	Location   Location `json:"location"`
}

// ScriptMetadata is the immutable static index fragment for one script.
type ScriptMetadata struct {
	Path                  string     `json:"path"`
	ClassName             string     `json:"class_name,omitempty"`
	BaseClass             string     `json:"base_class,omitempty"`
	ExtendsGDTest         bool       `json:"extends_gdtest"`
	FileTags              []string   `json:"file_tags,omitempty"`
	Methods               []Symbol   `json:"methods,omitempty"`
	Hooks                 []Symbol   `json:"hooks,omitempty"`
	Providers             []Provider `json:"providers,omitempty"`
	Dependencies          []string   `json:"dependencies,omitempty"`
	HasDynamicDependency  bool       `json:"has_dynamic_dependency,omitempty"`
	HasFocus              bool       `json:"has_focus,omitempty"`
	StructuralFingerprint string     `json:"structural_fingerprint"`
	ContentFingerprint    string     `json:"content_fingerprint"`
}

type parsedScript struct {
	metadata        ScriptMetadata
	plan            model.FilePlan
	tree            *ast.File
	source          []byte
	basePath        string
	baseName        string
	resolvedBase    string
	localFileTags   []string
	localMethodTags map[string][]string
	baseStructure   string
}

var hookNames = map[string]bool{
	"before_all": true, "after_all": true,
	"before_suite": true, "after_suite": true,
	"before_case": true, "after_case": true,
	"before_each": true, "after_each": true,
}

func inspectScript(relative string, source []byte, tree *ast.File, enforceContracts bool) (parsedScript, error) {
	cleanPath := normalizeRelative(relative)
	script := parsedScript{
		metadata: ScriptMetadata{Path: cleanPath},
		plan:     model.FilePlan{Path: cleanPath},
		tree:     tree,
		source:   source,
	}
	fileTags, methodTags, err := extractStaticTags(cleanPath, tree, enforceContracts)
	if err != nil {
		return parsedScript{}, err
	}
	script.localFileTags = fileTags
	script.localMethodTags = methodTags

	providers := make(map[string]*ast.FunctionDeclaration)
	functions := make([]*ast.FunctionDeclaration, 0)
	declaredHooks := make(map[string]*ast.FunctionDeclaration)
	var structure strings.Builder

	for _, statement := range tree.Statements {
		switch declaration := statement.(type) {
		case *ast.Directive:
			inspectDirective(&script, declaration)
		case *ast.FunctionDeclaration:
			functions = append(functions, declaration)
			structure.WriteString(functionSignature(declaration))
			structure.WriteByte('\n')
			if strings.HasSuffix(declaration.Name, "__cases") {
				providers[declaration.Name] = declaration
			}
		case *ast.SignalDeclaration:
			structure.WriteString("signal:")
			structure.WriteString(declaration.Name)
			structure.WriteString(parametersSignature(declaration.Parameters))
			structure.WriteByte('\n')
		case *ast.ClassDeclaration:
			structure.WriteString("class:")
			structure.WriteString(declaration.Name)
			structure.WriteByte(':')
			structure.WriteString(declaration.Extends)
			structure.WriteByte('\n')
		}
	}
	structure.WriteString("class_name:")
	structure.WriteString(script.metadata.ClassName)
	structure.WriteString("\nextends:")
	structure.WriteString(script.metadata.BaseClass)
	structure.WriteByte('\n')

	for _, function := range functions {
		location := sourceLocation(cleanPath, function.NameSpan)
		declarationSpan := functionDeclarationLocation(cleanPath, function)
		script.metadata.Methods = append(script.metadata.Methods, Symbol{
			Name:            function.Name,
			Location:        location,
			DeclarationSpan: declarationSpan,
		})
		if function.Name == "suite" && enforceContracts {
			if len(function.Parameters) != 0 {
				return parsedScript{}, staticDiagnosticError(
					cleanPath, function.NameSpan, "suite must take no arguments",
				)
			}
			if function.ReturnType != "" && function.ReturnType != "void" {
				return parsedScript{}, staticDiagnosticError(
					cleanPath, function.NameSpan, "suite must return void, got %s", function.ReturnType,
				)
			}
		}
		if function.Name == "get_case_timeout" {
			if err := validateTimeoutProvider(cleanPath, function); enforceContracts && err != nil {
				return parsedScript{}, err
			}
		}
		if hookNames[function.Name] {
			if err := validateHook(cleanPath, function); enforceContracts && err != nil {
				return parsedScript{}, err
			}
			declaredHooks[function.Name] = function
			script.metadata.Hooks = append(script.metadata.Hooks, Symbol{Name: function.Name, Location: location})
		}
		if strings.HasSuffix(function.Name, "__cases") {
			logical := strings.TrimSuffix(function.Name, "__cases")
			if err := validateProvider(cleanPath, function); enforceContracts && err != nil {
				return parsedScript{}, err
			}
			script.metadata.Providers = append(script.metadata.Providers, Provider{
				Name: function.Name, TestMethod: logical, ReturnType: function.ReturnType, Location: location,
			})
			continue
		}
		if strings.HasSuffix(function.Name, "__timeout") {
			if err := validateTimeoutProvider(cleanPath, function); enforceContracts && err != nil {
				return parsedScript{}, err
			}
			continue
		}
		if !strings.HasPrefix(function.Name, "test_") {
			continue
		}
		if enforceContracts && function.ReturnType != "" && function.ReturnType != "void" {
			return parsedScript{}, staticDiagnosticError(
				cleanPath, function.NameSpan, "test method %s must return void, got %s", function.Name, function.ReturnType,
			)
		}
		logical := strings.TrimSuffix(function.Name, "__only")
		if logical == "test_" {
			continue
		}
		required := 0
		for _, parameter := range function.Parameters {
			if parameter.Default == nil && !parameter.Variadic {
				required++
			}
		}
		if enforceContracts && required > 0 {
			provider := providers[logical+"__cases"]
			if provider == nil {
				return parsedScript{}, staticDiagnosticError(
					cleanPath, function.NameSpan, "%s has required parameters but no %s__cases provider", function.Name, logical,
				)
			}
		}
		focused := strings.HasSuffix(function.Name, "__only")
		script.metadata.HasFocus = script.metadata.HasFocus || focused
		script.plan.Cases = append(script.plan.Cases, model.CasePlan{
			ID: cleanPath + "::" + logical, Name: displayName(strings.TrimPrefix(logical, "test_")),
			MethodName: function.Name, Line: function.NameSpan.Start.Line, IsOnly: focused,
		})
	}
	for _, aliases := range [][2]string{{"before_case", "before_each"}, {"after_case", "after_each"}} {
		if declaredHooks[aliases[0]] != nil && declaredHooks[aliases[1]] != nil {
			if !enforceContracts {
				continue
			}
			return parsedScript{}, staticDiagnosticError(
				cleanPath, declaredHooks[aliases[1]].NameSpan,
				"hooks %s and %s are aliases and cannot both be defined", aliases[0], aliases[1],
			)
		}
	}

	dependencies := dependency.Analyze(tree)
	script.metadata.Dependencies = dependencies.Paths
	script.metadata.HasDynamicDependency = dependencies.Dynamic
	script.metadata.ContentFingerprint = fingerprint(source)
	script.baseStructure = structure.String()
	if err := applyEffectiveTags(&script, script.localFileTags); err != nil {
		if enforceContracts {
			return parsedScript{}, err
		}
	}
	return script, nil
}

func applyEffectiveTags(script *parsedScript, effectiveFileTags []string) error {
	script.metadata.FileTags = slices.Clone(effectiveFileTags)
	script.plan.Tags = slices.Clone(effectiveFileTags)
	methodEffective := make(map[string][]string, len(script.plan.Cases))
	for index := range script.plan.Cases {
		testCase := &script.plan.Cases[index]
		merged, err := model.MergeTags(effectiveFileTags, script.localMethodTags[testCase.MethodName])
		if err != nil {
			return staticDiagnosticError(
				script.metadata.Path,
				token.Span{Start: token.Position{Line: testCase.Line, Column: 1}},
				"invalid effective tags for %s: %s",
				testCase.MethodName,
				err.Error(),
			)
		}
		testCase.Tags = merged
		methodEffective[testCase.MethodName] = merged
	}
	for index := range script.metadata.Methods {
		if tags, ok := methodEffective[script.metadata.Methods[index].Name]; ok {
			script.metadata.Methods[index].Tags = slices.Clone(tags)
		} else {
			script.metadata.Methods[index].Tags = nil
		}
	}
	var structure strings.Builder
	structure.WriteString(script.baseStructure)
	if len(effectiveFileTags) > 0 {
		structure.WriteString("file_tags:")
		structure.WriteString(strings.Join(effectiveFileTags, ","))
		structure.WriteByte('\n')
	}
	for _, testCase := range script.plan.Cases {
		if len(testCase.Tags) == 0 {
			continue
		}
		structure.WriteString("case_tags:")
		structure.WriteString(testCase.MethodName)
		structure.WriteByte(':')
		structure.WriteString(strings.Join(testCase.Tags, ","))
		structure.WriteByte('\n')
	}
	script.metadata.StructuralFingerprint = fingerprint([]byte(structure.String()))
	return nil
}

func inspectDirective(script *parsedScript, directive *ast.Directive) {
	if directive.Name == "class_name" {
		if identifier, ok := directive.Value.(*ast.Identifier); ok {
			script.metadata.ClassName = identifier.Name
		}
		setBase(script, directive.Extends)
		return
	}
	if directive.Name == "extends" {
		setBase(script, directive.Value)
	}
}

func setBase(script *parsedScript, expression ast.Expression) {
	if expression == nil {
		return
	}
	if literal, ok := expression.(*ast.Literal); ok && literal.Kind == ast.StringLiteral {
		value := literalString(literal)
		script.metadata.BaseClass = value
		if strings.HasPrefix(value, "res://") {
			script.basePath = normalizeRelative(strings.TrimPrefix(value, "res://"))
		}
		return
	}
	script.baseName = expressionName(expression)
	script.metadata.BaseClass = script.baseName
}

func expressionName(expression ast.Expression) string {
	switch value := expression.(type) {
	case *ast.Identifier:
		return value.Name
	case *ast.MemberExpression:
		prefix := expressionName(value.Object)
		if prefix == "" {
			return value.Property
		}
		return prefix + "." + value.Property
	default:
		return ""
	}
}

func literalString(literal *ast.Literal) string {
	raw := literal.Raw
	if literal.RawPrefix && strings.HasPrefix(raw, "r") {
		raw = raw[1:]
	}
	delimiter := 1
	if literal.Triple {
		delimiter = 3
	}
	if len(raw) < delimiter*2 {
		return ""
	}
	return raw[delimiter : len(raw)-delimiter]
}

func validateProvider(filename string, function *ast.FunctionDeclaration) error {
	if len(function.Parameters) != 0 {
		return staticDiagnosticError(filename, function.NameSpan, "provider %s must take no arguments", function.Name)
	}
	validReturn := function.ReturnType == "" || function.ReturnType == "Array" || function.ReturnType == "Dictionary" ||
		strings.HasPrefix(function.ReturnType, "Array[") || strings.HasPrefix(function.ReturnType, "Dictionary[")
	if !validReturn {
		return staticDiagnosticError(filename, function.NameSpan, "provider %s must return Array or Dictionary, got %s", function.Name, function.ReturnType)
	}
	async := false
	for _, statement := range function.Body {
		ast.Inspect(statement, func(node ast.Node) bool {
			unary, ok := node.(*ast.UnaryExpression)
			if ok && unary.Operator == "await" {
				async = true
			}
			return true
		})
	}
	if async {
		return staticDiagnosticError(filename, function.NameSpan, "provider %s must be synchronous", function.Name)
	}
	return nil
}

func validateTimeoutProvider(filename string, function *ast.FunctionDeclaration) error {
	if len(function.Parameters) != 0 {
		return staticDiagnosticError(filename, function.NameSpan, "timeout provider %s must take no arguments", function.Name)
	}
	if function.ReturnType != "float" {
		return staticDiagnosticError(filename, function.NameSpan, "timeout provider %s must return float, got %s", function.Name, function.ReturnType)
	}
	async := false
	for _, statement := range function.Body {
		ast.Inspect(statement, func(node ast.Node) bool {
			unary, ok := node.(*ast.UnaryExpression)
			if ok && unary.Operator == "await" {
				async = true
			}
			return true
		})
	}
	if async {
		return staticDiagnosticError(filename, function.NameSpan, "timeout provider %s must be synchronous", function.Name)
	}
	return nil
}

func validateHook(filename string, function *ast.FunctionDeclaration) error {
	wantParameters := 1
	if function.Name == "before_all" || function.Name == "after_all" {
		wantParameters = 0
	}
	if len(function.Parameters) != wantParameters {
		return staticDiagnosticError(
			filename, function.NameSpan,
			"hook %s must take %d argument(s), got %d",
			function.Name, wantParameters, len(function.Parameters),
		)
	}
	if function.ReturnType != "" && function.ReturnType != "void" {
		return staticDiagnosticError(
			filename, function.NameSpan,
			"hook %s must return void, got %s",
			function.Name, function.ReturnType,
		)
	}
	return nil
}

func staticDiagnosticError(filename string, span token.Span, format string, arguments ...any) error {
	message := fmt.Sprintf(format, arguments...)
	location := sourceLocation(filename, span)
	return &DiagnosticError{
		Code:      "discovery.static",
		Message:   message,
		Location:  &location,
		formatted: fmt.Sprintf("discover %s:%d:%d: %s", filename, location.Line, location.Column, message),
	}
}

func functionSignature(function *ast.FunctionDeclaration) string {
	return fmt.Sprintf("func:%s:%t:%t%s->%s", function.Name, function.Static, function.Abstract, parametersSignature(function.Parameters), function.ReturnType)
}

func parametersSignature(parameters []ast.Parameter) string {
	var value strings.Builder
	value.WriteByte('(')
	for index, parameter := range parameters {
		if index > 0 {
			value.WriteByte(',')
		}
		value.WriteString(parameter.Name)
		value.WriteByte(':')
		value.WriteString(parameter.Type)
		if parameter.Default != nil {
			value.WriteString("=default")
		}
		if parameter.Variadic {
			value.WriteString("...")
		}
	}
	value.WriteByte(')')
	return value.String()
}

func resolveInheritance(scripts map[string]*parsedScript) {
	classes := make(map[string]string)
	ambiguous := make(map[string]bool)
	for filename, script := range scripts {
		name := script.metadata.ClassName
		if name == "" {
			continue
		}
		if _, exists := classes[name]; exists {
			ambiguous[name] = true
		} else {
			classes[name] = filename
		}
	}
	state := make(map[string]uint8)
	var resolve func(string) bool
	resolve = func(filename string) bool {
		script := scripts[filename]
		if script == nil {
			return false
		}
		if state[filename] == 2 {
			return script.metadata.ExtendsGDTest
		}
		if state[filename] == 1 {
			return false
		}
		state[filename] = 1
		base := ""
		switch {
		case script.baseName == "GDTest":
			script.metadata.ExtendsGDTest = true
		case script.basePath != "":
			base = script.basePath
		case script.baseName != "" && !ambiguous[script.baseName]:
			base = classes[script.baseName]
		}
		if base != "" {
			script.resolvedBase = base
			addDependency(&script.metadata, base)
			script.metadata.ExtendsGDTest = resolve(base)
		}
		state[filename] = 2
		return script.metadata.ExtendsGDTest
	}
	paths := make([]string, 0, len(scripts))
	for filename := range scripts {
		paths = append(paths, filename)
	}
	sort.Strings(paths)
	for _, filename := range paths {
		resolve(filename)
	}
}

func resolveInheritedTags(scripts map[string]*parsedScript) error {
	paths := make([]string, 0, len(scripts))
	for filename := range scripts {
		paths = append(paths, filename)
	}
	sort.Strings(paths)

	resolved := make(map[string][]string, len(scripts))
	state := make(map[string]uint8, len(scripts))
	var resolveFileTags func(string) ([]string, error)
	resolveFileTags = func(filename string) ([]string, error) {
		script := scripts[filename]
		if script == nil || !script.metadata.ExtendsGDTest {
			return nil, nil
		}
		if state[filename] == 2 {
			return resolved[filename], nil
		}
		if state[filename] == 1 {
			return nil, nil
		}
		state[filename] = 1
		var inherited []string
		if script.resolvedBase != "" {
			parentTags, err := resolveFileTags(script.resolvedBase)
			if err != nil {
				return nil, err
			}
			inherited = parentTags
		}
		effective, err := model.MergeTags(inherited, script.localFileTags)
		if err != nil {
			return nil, staticDiagnosticError(
				script.metadata.Path,
				token.Span{Start: token.Position{Line: 1, Column: 1}},
				"invalid inherited file tags: %s",
				err.Error(),
			)
		}
		resolved[filename] = effective
		state[filename] = 2
		return effective, nil
	}

	for _, filename := range paths {
		script := scripts[filename]
		if !script.metadata.ExtendsGDTest {
			continue
		}
		effectiveFileTags, err := resolveFileTags(filename)
		if err != nil {
			return err
		}
		if err := applyEffectiveTags(script, effectiveFileTags); err != nil {
			return err
		}
	}
	return nil
}

func addDependency(metadata *ScriptMetadata, filename string) {
	filename = normalizeRelative(filename)
	for _, existing := range metadata.Dependencies {
		if existing == filename {
			return
		}
	}
	metadata.Dependencies = append(metadata.Dependencies, filename)
	sort.Strings(metadata.Dependencies)
}

func sourceLocation(filename string, span token.Span) Location {
	return Location{
		Path:      filename,
		Line:      span.Start.Line,
		Column:    span.Start.Column,
		EndLine:   span.End.Line,
		EndColumn: span.End.Column,
	}
}

func functionDeclarationLocation(filename string, function *ast.FunctionDeclaration) *Location {
	if function == nil {
		return nil
	}
	start := function.NameSpan.Start
	start = earlierPosition(start, function.KeywordSpan.Start)
	start = earlierPosition(start, function.StaticSpan.Start)
	for _, annotation := range function.Annotations {
		if annotation != nil {
			start = earlierPosition(start, annotation.Span().Start)
		}
	}
	if start.Line <= 0 {
		return nil
	}
	end := function.NameSpan.End
	for _, parameter := range function.Parameters {
		end = laterPosition(end, parameterEndPosition(parameter))
	}
	end = laterPosition(end, function.ReturnArrowSpan.End)
	end = laterPosition(end, function.ReturnTypeSpan.End)
	if len(function.Body) > 0 {
		end = laterPosition(end, statementsEndPosition(function.Body))
	}
	if end.Line < start.Line || (end.Line == start.Line && end.Column < start.Column) {
		end = start
	}
	location := Location{
		Path:      filename,
		Line:      start.Line,
		Column:    start.Column,
		EndLine:   end.Line,
		EndColumn: end.Column,
	}
	return &location
}

func earlierPosition(first, second token.Position) token.Position {
	if second.Line <= 0 {
		return first
	}
	if first.Line <= 0 || second.Line < first.Line ||
		(second.Line == first.Line && second.Column < first.Column) {
		return second
	}
	return first
}

func laterPosition(first, second token.Position) token.Position {
	if second.Line <= 0 {
		return first
	}
	if first.Line <= 0 || second.Line > first.Line ||
		(second.Line == first.Line && second.Column > first.Column) {
		return second
	}
	return first
}

func parameterEndPosition(parameter ast.Parameter) token.Position {
	end := parameter.NameSpan.End
	end = laterPosition(end, parameter.TypeSpan.End)
	end = laterPosition(end, parameter.VariadicSpan.End)
	if parameter.Default != nil {
		end = laterPosition(end, expressionEndPosition(parameter.Default))
	}
	if end.Line <= 0 {
		return parameter.Span().End
	}
	return end
}

func statementsEndPosition(statements []ast.Statement) token.Position {
	if len(statements) == 0 {
		return token.Position{}
	}
	return statementEndPosition(statements[len(statements)-1])
}

func statementEndPosition(statement ast.Statement) token.Position {
	if statement == nil {
		return token.Position{}
	}
	switch node := statement.(type) {
	case *ast.IfStatement:
		if len(node.Else) > 0 {
			return statementsEndPosition(node.Else)
		}
		if len(node.Branches) > 0 {
			lastBranch := node.Branches[len(node.Branches)-1]
			if len(lastBranch.Body) > 0 {
				return statementsEndPosition(lastBranch.Body)
			}
		}
	case *ast.ForStatement:
		if len(node.Body) > 0 {
			return statementsEndPosition(node.Body)
		}
	case *ast.WhileStatement:
		if len(node.Body) > 0 {
			return statementsEndPosition(node.Body)
		}
	case *ast.MatchStatement:
		if len(node.Cases) > 0 {
			lastCase := node.Cases[len(node.Cases)-1]
			if len(lastCase.Body) > 0 {
				return statementsEndPosition(lastCase.Body)
			}
		}
	case *ast.VariableDeclaration:
		if node.Value != nil {
			return expressionEndPosition(node.Value)
		}
	case *ast.Assignment:
		if node.Value != nil {
			return expressionEndPosition(node.Value)
		}
	case *ast.ReturnStatement:
		if node.Value != nil {
			return expressionEndPosition(node.Value)
		}
	case *ast.ExpressionStatement:
		if node.Expression != nil {
			return expressionEndPosition(node.Expression)
		}
	}
	return statement.Span().End
}

func expressionEndPosition(expression ast.Expression) token.Position {
	if expression == nil {
		return token.Position{}
	}
	switch node := expression.(type) {
	case *ast.LambdaExpression:
		if len(node.Body) > 0 {
			return statementsEndPosition(node.Body)
		}
		end := node.KeywordSpan.End
		end = laterPosition(end, node.NameSpan.End)
		for _, parameter := range node.Parameters {
			end = laterPosition(end, parameterEndPosition(parameter))
		}
		end = laterPosition(end, node.ReturnArrowSpan.End)
		end = laterPosition(end, node.ReturnTypeSpan.End)
		if end.Line > 0 {
			return end
		}
	case *ast.BinaryExpression:
		if node.Right != nil {
			return expressionEndPosition(node.Right)
		}
	case *ast.TernaryExpression:
		if node.Alternative != nil {
			return expressionEndPosition(node.Alternative)
		}
	case *ast.UnaryExpression:
		if node.Operand != nil {
			return expressionEndPosition(node.Operand)
		}
	case *ast.CallExpression:
		if len(node.Arguments) > 0 {
			lastArgument := node.Arguments[len(node.Arguments)-1]
			argumentEnd := expressionEndPosition(lastArgument)
			if node.Span().End == lastArgument.Span().End && argumentEnd.Line > 0 {
				return argumentEnd
			}
			return laterPosition(node.Span().End, argumentEnd)
		}
	}
	return expression.Span().End
}

func normalizeRelative(filename string) string {
	return path.Clean(strings.TrimPrefix(strings.ReplaceAll(filename, `\`, "/"), "./"))
}

func fingerprint(value []byte) string {
	sum := sha256.Sum256(value)
	return hex.EncodeToString(sum[:])
}
