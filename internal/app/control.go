package app

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strings"
	"sync"
)

const (
	maxRequestIDBytes      = 128
	maxControlMessageBytes = 64 << 10
)

type controlCommand struct {
	Type      string `json:"type"`
	RequestID string `json:"request_id,omitempty"`
}

func validateRequestID(value string) error {
	if value == "" {
		return nil
	}
	if len(value) > maxRequestIDBytes {
		return fmt.Errorf("request ID length %d exceeds %d bytes", len(value), maxRequestIDBytes)
	}
	for index := range len(value) {
		character := value[index]
		if character < 0x21 || character > 0x7e {
			return fmt.Errorf("request ID %q must contain only printable non-whitespace ASCII characters", value)
		}
		if character == '/' || character == '\\' {
			return fmt.Errorf("request ID %q must not contain path separators", value)
		}
	}
	return nil
}

func resolveRequestID(requested string) (string, error) {
	if err := validateRequestID(requested); err != nil {
		return "", err
	}
	if requested != "" {
		return requested, nil
	}
	return newID(), nil
}

type synchronizedErrWriter struct {
	mu            sync.Mutex
	writer        io.Writer
	controlClosed bool
}

func (w *synchronizedErrWriter) Write(data []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.writer.Write(data)
}

func (w *synchronizedErrWriter) writeControlDiagnostic(format string, arguments ...any) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.controlClosed || w.writer == nil {
		return
	}
	_, _ = fmt.Fprintf(w.writer, format, arguments...)
}

func (w *synchronizedErrWriter) closeControl() {
	w.mu.Lock()
	w.controlClosed = true
	w.mu.Unlock()
}

// withControlStdin attaches an opt-in stdin cancellation listener to ctx.
// Receiving EOF or `{"type":"cancel"}` (optionally scoped by `request_id`)
// cancels only this invocation's derived context. The returned stop function
// detaches diagnostics and cancels the derived context without blocking on a
// still-open stdin pipe when the command finishes normally.
func withControlStdin(
	ctx context.Context,
	enabled bool,
	requestID string,
	streams IO,
) (context.Context, IO, func()) {
	if !enabled {
		return ctx, streams, func() {}
	}
	controlCtx, cancel := context.WithCancel(ctx)
	safeErr := &synchronizedErrWriter{writer: streams.Err}
	updatedStreams := streams
	updatedStreams.Err = safeErr
	done := make(chan struct{})
	var stopOnce sync.Once
	stop := func() {
		stopOnce.Do(func() {
			close(done)
			cancel()
			safeErr.closeControl()
		})
	}
	go readControlLoop(streams.In, requestID, cancel, done, safeErr)
	return controlCtx, updatedStreams, stop
}

func readControlLoop(
	input io.Reader,
	requestID string,
	cancel context.CancelFunc,
	done <-chan struct{},
	diagnostics *synchronizedErrWriter,
) {
	if input == nil {
		return
	}
	reader := bufio.NewReaderSize(input, 4096)
	for {
		line, err := readBoundedControlLine(reader, maxControlMessageBytes)
		select {
		case <-done:
			return
		default:
		}
		if err != nil {
			if errors.Is(err, io.EOF) {
				cancel()
				return
			}
			if errors.Is(err, errControlMessageTooLarge) {
				diagnostics.writeControlDiagnostic(
					"gdtest: control-stdin: %v; stopping control listener\n", err,
				)
				return
			}
			diagnostics.writeControlDiagnostic(
				"gdtest: control-stdin: read error (%v); canceling request\n", err,
			)
			cancel()
			return
		}
		trimmed := bytes.TrimSpace(line)
		if len(trimmed) == 0 {
			continue
		}
		var command controlCommand
		if unmarshalErr := json.Unmarshal(trimmed, &command); unmarshalErr != nil {
			diagnostics.writeControlDiagnostic(
				"gdtest: control-stdin: ignoring malformed control message: %v\n", unmarshalErr,
			)
			continue
		}
		switch command.Type {
		case "cancel":
			if command.RequestID != "" && requestID != "" && command.RequestID != requestID {
				diagnostics.writeControlDiagnostic(
					"gdtest: control-stdin: ignoring cancel for request_id %q (active %q)\n",
					command.RequestID, requestID,
				)
				continue
			}
			cancel()
			return
		default:
			diagnostics.writeControlDiagnostic(
				"gdtest: control-stdin: ignoring unsupported control command %q\n",
				strings.TrimSpace(command.Type),
			)
		}
	}
}

var errControlMessageTooLarge = errors.New("control message exceeds 65536 bytes")

func readBoundedControlLine(reader *bufio.Reader, maxBytes int) ([]byte, error) {
	line := make([]byte, 0, 256)
	for {
		fragment, err := reader.ReadSlice('\n')
		if len(line)+len(fragment) > maxBytes {
			return nil, errControlMessageTooLarge
		}
		line = append(line, fragment...)
		switch {
		case errors.Is(err, bufio.ErrBufferFull):
			continue
		case errors.Is(err, io.EOF) && len(line) == 0:
			return nil, io.EOF
		case errors.Is(err, io.EOF):
			return line, nil
		case err != nil:
			return nil, err
		default:
			return line, nil
		}
	}
}
