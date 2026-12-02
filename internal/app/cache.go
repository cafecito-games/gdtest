package app

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/cafecito-games/gdtest/internal/cache"
	"github.com/cafecito-games/gdtest/internal/config"
	"github.com/cafecito-games/gdtest/internal/version"
	"github.com/spf13/cobra"
)

// retentionPolicy translates user configuration into a cache bound.
func retentionPolicy(userConfig config.User) cache.Policy {
	trees := cache.Retention{MaxAge: time.Duration(userConfig.CacheMaxAge)}
	return cache.Policy{
		Classes: map[string]cache.Retention{
			cache.ClassAST:      trees,
			cache.ClassManifest: {MaxAge: time.Duration(userConfig.CacheManifestMaxAge)},
		},
		// Entries written by an older cache layout carry no class.
		Default:  trees,
		MaxBytes: userConfig.CacheMaxBytes,
		// The running build publishes into this namespace, so a sweep must
		// never remove the directory out from under it.
		CurrentNamespace: version.BuildID(),
	}
}

func cachePath(streams IO) error {
	root, err := cache.DefaultRoot()
	if err != nil {
		return err
	}
	_, err = fmt.Fprintln(streams.Out, root)
	return err
}

// cacheSummary reports one measurement's totals as diagnostic lines. Doctor is
// where someone looks when the tool misbehaves, and an oversized cache is one
// of the things worth seeing there.
func cacheSummary(footprint cache.Footprint) string {
	entries := 0
	var total int64
	for _, namespace := range footprint.Namespaces {
		entries += namespace.Entries
		total += namespace.Bytes
	}
	return fmt.Sprintf(
		"cache_root: %s\ncache_entries: %d\ncache_bytes: %d\ndaemon_bytes: %d\n",
		footprint.Root, entries, total, footprint.DaemonBytes,
	)
}

// formatFootprint renders totals and the per-namespace breakdown from a single
// measurement, so the two cannot disagree when another process clears a
// namespace while this command runs.
func formatFootprint(footprint cache.Footprint) string {
	var output strings.Builder
	output.WriteString(cacheSummary(footprint))
	for _, namespace := range footprint.Namespaces {
		fmt.Fprintf(
			&output, "namespace: %s entries=%d bytes=%d\n",
			namespace.Namespace, namespace.Entries, namespace.Bytes,
		)
	}
	return output.String()
}

func cacheSize(ctx context.Context, root string, streams IO) error {
	footprint, err := cache.Usage(ctx, root)
	if err != nil {
		return err
	}
	_, err = fmt.Fprint(streams.Out, formatFootprint(footprint))
	return err
}

func cacheClear(ctx context.Context, root string, options cache.ClearOptions, streams IO) error {
	report, err := cache.Clear(ctx, root, options, time.Now())
	if err != nil {
		return err
	}
	return printReclaimed(streams, report, false)
}

func cacheSweep(ctx context.Context, root string, policy cache.Policy, streams IO) error {
	report, err := cache.Sweep(ctx, root, policy, time.Now())
	if err != nil {
		return err
	}
	return printReclaimed(streams, report, true)
}

func printReclaimed(streams IO, report cache.SweepReport, withRemaining bool) error {
	if _, err := fmt.Fprintf(
		streams.Out,
		"removed_entries: %d\nremoved_bytes: %d\nremoved_namespaces: %d\n",
		report.RemovedEntries, report.RemovedBytes, report.RemovedNamespaces,
	); err != nil {
		return err
	}
	if !withRemaining {
		return nil
	}
	_, err := fmt.Fprintf(
		streams.Out, "remaining_entries: %d\nremaining_bytes: %d\n",
		report.RemainingEntries, report.RemainingBytes,
	)
	return err
}

func newCacheCommand(streams IO) *cobra.Command {
	command := &cobra.Command{
		Use:   "cache",
		Short: "Inspect and reclaim the analysis cache",
		Args:  cobra.NoArgs,
		RunE: func(_ *cobra.Command, _ []string) error {
			return errors.New("cache requires path, size, clear, or sweep")
		},
	}
	command.AddCommand(
		&cobra.Command{
			Use:   "path",
			Short: "Print the cache directory",
			Args:  cobra.NoArgs,
			RunE: func(_ *cobra.Command, _ []string) error {
				return cachePath(streams)
			},
		},
		&cobra.Command{
			Use:   "size",
			Short: "Report cache entry counts and bytes per namespace",
			Args:  cobra.NoArgs,
			RunE: func(command *cobra.Command, _ []string) error {
				root, err := cache.DefaultRoot()
				if err != nil {
					return err
				}
				return cacheSize(command.Context(), root, streams)
			},
		},
		newCacheClearCommand(streams),
		newCacheSweepCommand(streams),
	)
	return command
}

func newCacheClearCommand(streams IO) *cobra.Command {
	var namespace string
	var olderThan time.Duration
	command := &cobra.Command{
		Use:   "clear",
		Short: "Remove cached analysis artifacts",
		Long: "Remove cached analysis artifacts. Daemon state is never removed, " +
			"so clearing the cache cannot interrupt a running daemon, and the " +
			"next run re-parses whatever it needs.",
		Args: cobra.NoArgs,
		RunE: func(command *cobra.Command, _ []string) error {
			// Validate before resolving the cache directory, so a refused
			// invocation cannot reach it at all. This command deletes, and a
			// misread flag must fail before anything is removed.
			//
			// A selector supplied as an empty string is not an absent
			// selector; treating it as one would silently widen the removal
			// from a single build to every build.
			if command.Flags().Changed("namespace") && namespace == "" {
				return errors.New("--namespace must name a build namespace when supplied")
			}
			// A hit refreshes an entry's recency at most once per grace
			// period, so a cutoff near that grace cannot honor its own promise
			// to keep entries used more recently than the given duration. An
			// omitted flag means remove everything; an explicit value, zero
			// included, is a cutoff and must be one the flag can honor.
			if command.Flags().Changed("older-than") && olderThan < config.MinimumCacheAge {
				return fmt.Errorf(
					"--older-than must be at least %s, since an entry's last use is recorded only every %s",
					config.MinimumCacheAge, cache.RecencyGrace,
				)
			}
			root, err := cache.DefaultRoot()
			if err != nil {
				return err
			}
			return cacheClear(
				command.Context(), root,
				cache.ClearOptions{Namespace: namespace, OlderThan: olderThan}, streams,
			)
		},
	}
	command.Flags().StringVar(&namespace, "namespace", "", "restrict removal to one build namespace")
	command.Flags().DurationVar(
		&olderThan, "older-than", 0,
		"keep entries used more recently than this duration, at least "+
			config.MinimumCacheAge.String()+" (omit to remove every entry)",
	)
	return command
}

func newCacheSweepCommand(streams IO) *cobra.Command {
	return &cobra.Command{
		Use:   "sweep",
		Short: "Apply the configured retention policy now",
		Args:  cobra.NoArgs,
		RunE: func(command *cobra.Command, _ []string) error {
			root, err := cache.DefaultRoot()
			if err != nil {
				return err
			}
			userConfig, err := config.LoadUser()
			if err != nil {
				return err
			}
			return cacheSweep(command.Context(), root, retentionPolicy(userConfig), streams)
		},
	}
}
