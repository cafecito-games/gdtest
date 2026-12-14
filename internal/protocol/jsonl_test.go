package protocol

import (
	"bytes"
	"io"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestJSONLRoundTrip(t *testing.T) {
	t.Parallel()

	var buffer bytes.Buffer
	want := Envelope{Version: Version, Type: "ping", RequestID: "request-1"}
	require.NoError(t, NewEncoder(&buffer).Encode(want))
	var got Envelope
	require.NoError(t, NewDecoder(&buffer, 1024).Decode(&got))
	assert.Equal(t, want, got)
}

func TestDecoderRejectsOversizedLine(t *testing.T) {
	t.Parallel()

	input := strings.NewReader(`{"type":"` + strings.Repeat("x", 40) + `"}` + "\n")
	var value Envelope
	err := NewDecoder(input, 16).Decode(&value)
	require.Error(t, err)
	assert.Contains(t, err.Error(), "exceeds")
}

func TestDefaultDecoderAcceptsLargeProjectManifest(t *testing.T) {
	t.Parallel()

	input := strings.NewReader(`{"payload":"` + strings.Repeat("x", 2<<20) + `"}` + "\n")
	var value map[string]string

	require.NoError(t, NewDecoder(input, DefaultMaxMessageSize).Decode(&value))
	assert.Len(t, value["payload"], 2<<20)
}

func TestDecoderRejectsExcessiveNestingButIgnoresDelimitersInStrings(t *testing.T) {
	t.Parallel()

	deep := strings.Repeat(`[`, DefaultMaxNesting+1) + strings.Repeat(`]`, DefaultMaxNesting+1) + "\n"
	var value any
	err := NewDecoder(strings.NewReader(deep), DefaultMaxMessageSize).Decode(&value)
	require.Error(t, err)
	assert.Contains(t, err.Error(), "nesting")

	var envelope Envelope
	require.NoError(t, NewDecoder(
		strings.NewReader("{\"version\":1,\"type\":\"[{escaped}\\\"\"}\n"),
		DefaultMaxMessageSize,
	).Decode(&envelope))
	assert.Equal(t, "[{escaped}\"", envelope.Type)
}

func TestDecoderReportsTruncatedFinalFrameAsEOF(t *testing.T) {
	t.Parallel()

	// A peer killed mid-frame leaves an unterminated line. Callers distinguish
	// a dead peer from a live one that sent nonsense, so the resulting JSON
	// syntax error must keep io.EOF in its chain.
	var value Envelope
	err := NewDecoder(strings.NewReader(`{"type":"event","payl`), 1024).Decode(&value)
	require.Error(t, err)
	assert.ErrorIs(t, err, io.EOF)
	assert.Contains(t, err.Error(), "truncated")

	// A live peer that sends a complete but malformed frame is not a dead peer.
	err = NewDecoder(strings.NewReader("{\"type\":}\n"), 1024).Decode(&value)
	require.Error(t, err)
	assert.NotErrorIs(t, err, io.EOF)

	// A final complete frame without its newline still decodes.
	var tail Envelope
	require.NoError(t, NewDecoder(strings.NewReader(`{"type":"ping"}`), 1024).Decode(&tail))
	assert.Equal(t, "ping", tail.Type)
}
