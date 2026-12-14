package astcache

import (
	"context"
	"fmt"
	"path/filepath"
	"sync"
	"testing"

	"github.com/cafecito-games/gdparser"
	"github.com/cafecito-games/gdparser/ast"
	"github.com/cafecito-games/gdtest/internal/cache"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestParserCachesAndRoundTripsACompleteSyntaxTree(t *testing.T) {
	t.Parallel()
	store, err := cache.Open(t.TempDir(), 1<<20)
	require.NoError(t, err)
	parser, err := New(store, "tool-a", "parser-a")
	require.NoError(t, err)
	parsed := 0
	parser.parse = func(name string, source []byte) (*ast.File, error) {
		parsed++
		return gdparser.ParseFile(name, source)
	}
	source := []byte(`extends GDTest

func test_value(input: int = 1) -> void:
	var values: Array[int] = [input, 2]
	var labels: Dictionary[String, int] = {"input": input}
	if values.size() > 1:
		expect_equal(values[0], labels["input"])
`)

	first, err := parser.Parse(context.Background(), "tests/value.test.gd", source)
	require.NoError(t, err)
	second, err := parser.Parse(context.Background(), "tests/value.test.gd", source)
	require.NoError(t, err)
	assert.Equal(t, first, second)
	assert.Equal(t, 1, parsed)
}

func TestParserRejectsCorruptApplicationPayloadAndRecomputes(t *testing.T) {
	t.Parallel()
	store, err := cache.Open(t.TempDir(), 1<<20)
	require.NoError(t, err)
	parser, err := New(store, "tool-a", "parser-a")
	require.NoError(t, err)
	source := []byte("extends GDTest\n")
	key := cache.Key("tool-a", "parser-a", []byte(schemaVersion+"\x00tests/value.test.gd"), source)
	require.NoError(t, store.Put(context.Background(), key, []byte("not a gob artifact")))
	parsed := 0
	parser.parse = func(name string, data []byte) (*ast.File, error) {
		parsed++
		return gdparser.ParseFile(name, data)
	}

	tree, err := parser.Parse(context.Background(), "tests/value.test.gd", source)
	require.NoError(t, err)
	assert.Equal(t, "tests/value.test.gd", tree.Name)
	assert.Equal(t, 1, parsed)
	_, err = parser.Parse(context.Background(), "tests/value.test.gd", source)
	require.NoError(t, err)
	assert.Equal(t, 1, parsed)
}

func TestParserIdentityIsPathRelativeAndVersioned(t *testing.T) {
	t.Parallel()
	store, err := cache.Open(t.TempDir(), 1<<20)
	require.NoError(t, err)
	first, err := New(store, "tool-a", "parser-a")
	require.NoError(t, err)
	second, err := New(store, "tool-a", "parser-b")
	require.NoError(t, err)
	firstCount, secondCount := 0, 0
	first.parse = func(name string, source []byte) (*ast.File, error) {
		firstCount++
		return gdparser.ParseFile(name, source)
	}
	second.parse = func(name string, source []byte) (*ast.File, error) {
		secondCount++
		return gdparser.ParseFile(name, source)
	}
	source := []byte("extends GDTest\n")

	_, err = first.Parse(context.Background(), "tests/value.test.gd", source)
	require.NoError(t, err)
	_, err = first.Parse(context.Background(), "tests/value.test.gd", source)
	require.NoError(t, err)
	_, err = second.Parse(context.Background(), "tests/value.test.gd", source)
	require.NoError(t, err)
	assert.Equal(t, 1, firstCount)
	assert.Equal(t, 1, secondCount)

	_, err = first.Parse(context.Background(), filepath.Join(string(filepath.Separator), "tmp", "value.gd"), source)
	require.Error(t, err)
}

func TestParserRoundTripsTagDirectiveCommentsAndTrivia(t *testing.T) {
	t.Parallel()
	store, err := cache.Open(t.TempDir(), 1<<20)
	require.NoError(t, err)
	parser, err := New(store, "tool-a", "parser-a")
	require.NoError(t, err)
	source := []byte("# @tags: smoke, unit\nextends GDTest\n\n# @tags: fast\nfunc test_tagged() -> void:\n\tpass\n")

	first, err := parser.Parse(context.Background(), "tests/tagged.test.gd", source)
	require.NoError(t, err)
	second, err := parser.Parse(context.Background(), "tests/tagged.test.gd", source)
	require.NoError(t, err)
	assert.Equal(t, first, second)
	require.GreaterOrEqual(t, len(second.Statements), 4)
	headerComment, ok := second.Statements[0].(*ast.Comment)
	require.True(t, ok)
	assert.Equal(t, "# @tags: smoke, unit", headerComment.Text)
	methodComment, ok := second.Statements[2].(*ast.Comment)
	require.True(t, ok)
	assert.Equal(t, "# @tags: fast", methodComment.Text)
	assert.Equal(t, 1, methodComment.BlankLinesBefore)
}

func TestParserConcurrentParseAndEncode(t *testing.T) {
	t.Parallel()
	store, err := cache.Open(t.TempDir(), 8<<20)
	require.NoError(t, err)

	sources := []string{
		`# @tags: smoke, unit
extends GDTest

@export var count: int = 1  # trailing comment

func test_comment_first() -> void:
	expect_equal(count, 1)
`,
		`extends GDTest

signal updated(value: int)

enum State {
	IDLE = 0,
	RUNNING = 1,
}

class Helper extends RefCounted:
	var label: String = "ok":
		get:
			return label
		set(value):
			label = value
`,
		`extends GDTest

func test_control_flow(items: Array[int] = [1, 2, 3]) -> int:
	var total: int = 0
	for item: int in items:
		if item == 1:
			continue
		elif item == 2:
			total += item
		else:
			break
	while total < 10:
		total += 1
	match items:
		[var first, ..]:
			return first + total
		_:
			pass
	return total
`,
		`# leading comment
extends GDTest

func test_expressions() -> void:
	var mapper := func(value: int) -> int:
		return -value if value > 0 else value
	var table: Dictionary[String, int] = {"a": mapper.call(2)}
	var node: Node = $Child/SubNode as Node
	var unique: Node = %UniqueNode
	if node is Object and unique != null:
		expect_equal(table["a"], -2)
`,
	}

	const workerCount = 16
	start := make(chan struct{})
	errorsChannel := make(chan error, workerCount)
	var waitGroup sync.WaitGroup
	for workerIndex := range workerCount {
		waitGroup.Add(1)
		go func(index int) {
			defer waitGroup.Done()
			<-start
			parser, createErr := New(store, "tool-concurrent", "parser-concurrent")
			if createErr != nil {
				errorsChannel <- createErr
				return
			}
			source := []byte(sources[index%len(sources)])
			relative := fmt.Sprintf("tests/concurrent_%02d.test.gd", index)
			first, parseErr := parser.Parse(context.Background(), relative, source)
			if parseErr != nil {
				errorsChannel <- fmt.Errorf("%s first parse: %w", relative, parseErr)
				return
			}
			second, hitErr := parser.Parse(context.Background(), relative, source)
			if hitErr != nil {
				errorsChannel <- fmt.Errorf("%s cached parse: %w", relative, hitErr)
				return
			}
			if !assert.Equal(t, first, second) {
				errorsChannel <- fmt.Errorf("%s cached AST mismatch", relative)
			}
		}(workerIndex)
	}
	close(start)
	waitGroup.Wait()
	close(errorsChannel)
	for workerErr := range errorsChannel {
		require.NoError(t, workerErr)
	}
}
