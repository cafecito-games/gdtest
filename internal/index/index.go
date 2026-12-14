// Package index composes content-addressed static discovery without embedding
// worktree paths in reusable cache identities.
package index

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"path/filepath"
	"runtime/debug"
	"sort"
	"strings"

	"github.com/cafecito-games/gdparser/ast"
	"github.com/cafecito-games/gdtest/internal/astcache"
	"github.com/cafecito-games/gdtest/internal/cache"
	"github.com/cafecito-games/gdtest/internal/discovery"
	"github.com/cafecito-games/gdtest/internal/generation"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/version"
	sourcewatch "github.com/cafecito-games/gdtest/internal/watch"
)

const (
	gdparserModule        = "github.com/cafecito-games/gdparser"
	manifestSchemaVersion = "static-manifest-v2"
)

type cachedManifest struct {
	Schema   string             `json:"schema"`
	Manifest discovery.Manifest `json:"manifest"`
}

// Discover returns a verified manifest, reusing an analysis artifact when all
// source and configuration inputs have the same content identity.
func Discover(ctx context.Context, root string, options discovery.Options) (discovery.Manifest, error) {
	store, err := cache.Default(version.BuildID())
	if err != nil {
		return discovery.Discover(root, options)
	}
	return discoverWithStore(ctx, root, options, store)
}

func discoverWithStore(
	ctx context.Context,
	root string,
	options discovery.Options,
	store *cache.Store,
) (discovery.Manifest, error) {
	paths, err := sourcewatch.RelevantPaths(ctx, root)
	if err != nil {
		return discovery.Manifest{}, err
	}
	sources := paths[:0]
	for _, name := range paths {
		if strings.EqualFold(filepath.Ext(name), ".gd") {
			sources = append(sources, name)
		}
	}
	sort.Strings(sources)
	snapshot, err := generation.BuildContent(ctx, root, sources)
	if err != nil {
		return discovery.Manifest{}, fmt.Errorf("fingerprint discovery inputs: %w", err)
	}
	configuration, err := json.Marshal(options)
	if err != nil {
		return discovery.Manifest{}, fmt.Errorf("encode discovery configuration: %w", err)
	}
	content, err := json.Marshal(snapshot)
	if err != nil {
		return discovery.Manifest{}, fmt.Errorf("encode discovery content identity: %w", err)
	}
	key := cache.Key(version.BuildID(), manifestSchemaVersion+"\x00"+parserVersion(), configuration, content)
	trees, err := store.Section(cache.ClassAST)
	if err != nil {
		return discovery.Manifest{}, err
	}
	manifests, err := store.Section(cache.ClassManifest)
	if err != nil {
		return discovery.Manifest{}, err
	}
	parser, err := astcache.New(trees, version.BuildID(), parserVersion())
	if err != nil {
		return discovery.Manifest{}, err
	}
	discover := func(discoverCtx context.Context) (discovery.Manifest, error) {
		return discovery.DiscoverWithParser(root, options, func(relative string, source []byte) (*ast.File, error) {
			return parser.Parse(discoverCtx, relative, source)
		})
	}
	encoded, err := manifests.GetOrCompute(ctx, key, func(computeCtx context.Context) ([]byte, error) {
		manifest, discoverErr := discover(computeCtx)
		if discoverErr != nil {
			return nil, discoverErr
		}
		return json.Marshal(cachedManifest{Schema: manifestSchemaVersion, Manifest: manifest})
	})
	if err != nil {
		return discovery.Manifest{}, err
	}
	manifest, err := decodeManifest(encoded)
	if err != nil {
		// The cache envelope may be intact while its application payload is not.
		// Recompute rather than trusting or exposing a malformed analysis result.
		manifest, discoverErr := discover(ctx)
		if discoverErr != nil {
			return discovery.Manifest{}, discoverErr
		}
		fresh, marshalErr := json.Marshal(cachedManifest{Schema: manifestSchemaVersion, Manifest: manifest})
		if marshalErr == nil {
			_ = manifests.Put(ctx, key, fresh)
		}
		return manifest, nil
	}
	return manifest, nil
}

func decodeManifest(data []byte) (discovery.Manifest, error) {
	var envelope cachedManifest
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&envelope); err != nil {
		return discovery.Manifest{}, fmt.Errorf("decode cached discovery manifest: %w", err)
	}
	var trailing any
	if err := decoder.Decode(&trailing); err == nil {
		return discovery.Manifest{}, errors.New("decode cached discovery manifest: trailing content")
	} else if !errors.Is(err, io.EOF) {
		return discovery.Manifest{}, fmt.Errorf("decode cached discovery manifest: trailing content: %w", err)
	}
	if envelope.Schema != manifestSchemaVersion {
		return discovery.Manifest{}, fmt.Errorf("decode cached discovery manifest: unsupported schema %q", envelope.Schema)
	}
	manifest := envelope.Manifest
	if manifest.ContentFingerprint == "" || manifest.StructuralFingerprint == "" {
		return discovery.Manifest{}, fmt.Errorf("decode cached discovery manifest: missing fingerprints")
	}
	for _, file := range manifest.Files {
		if err := model.ValidateTags(file.Tags); err != nil {
			return discovery.Manifest{}, fmt.Errorf("decode cached discovery manifest: file %q: %w", file.Path, err)
		}
		for _, testCase := range file.Cases {
			if err := model.ValidateTags(testCase.Tags); err != nil {
				return discovery.Manifest{}, fmt.Errorf("decode cached discovery manifest: case %q: %w", testCase.ID, err)
			}
		}
	}
	for _, script := range manifest.Scripts {
		if err := model.ValidateTags(script.FileTags); err != nil {
			return discovery.Manifest{}, fmt.Errorf("decode cached discovery manifest: script %q: %w", script.Path, err)
		}
		for _, method := range script.Methods {
			if err := model.ValidateTags(method.Tags); err != nil {
				return discovery.Manifest{}, fmt.Errorf("decode cached discovery manifest: method %q in %q: %w", method.Name, script.Path, err)
			}
		}
	}
	return manifest, nil
}

func parserVersion() string {
	if info, ok := debug.ReadBuildInfo(); ok {
		for _, dependency := range info.Deps {
			if dependency.Path == gdparserModule {
				if dependency.Replace != nil {
					return dependency.Replace.Path + "@" + dependency.Replace.Version
				}
				return dependency.Path + "@" + dependency.Version
			}
		}
	}
	return gdparserModule + "@unknown"
}
