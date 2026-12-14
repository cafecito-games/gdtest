// Package projectlayout resolves the logical file tree of one project,
// including the directory links the project explicitly trusts.
//
// Godot resolves res:// through the operating system, so a directory symbolic
// link inside a project is part of that project as far as the engine is
// concerned. Walking such a link is nonetheless a decision about trust: the
// target may live anywhere on the machine. A project therefore names the links
// it trusts in gdtest.json, and only those are followed. Every other symbolic
// link to a directory is reported to the caller as unfollowed so that a tool
// can say so instead of silently omitting the files beneath it.
package projectlayout

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"github.com/cafecito-games/gdtest/internal/config"
	"github.com/cafecito-games/gdtest/internal/pathglob"
)

// Link is one trusted directory mount.
type Link struct {
	// Prefix is the logical project-relative path the link occupies.
	Prefix string
	// Target is the canonical absolute directory the link resolves to.
	Target string
}

// Layout is the resolved logical file tree of one project.
type Layout struct {
	// Root is the canonical absolute project root.
	Root string
	// Links are the trusted directory mounts, ordered by prefix.
	Links []Link
}

// Load resolves the layout described by the project's gdtest.json.
func Load(root string) (Layout, error) {
	projectConfig, err := config.Load(root)
	if err != nil {
		return Layout{}, err
	}
	return Resolve(root, projectConfig.LinkedRoots)
}

// Resolve canonicalizes root and the trusted directory links beneath it.
func Resolve(root string, linkedRoots []string) (Layout, error) {
	canonical, err := canonicalDirectory(root)
	if err != nil {
		return Layout{}, fmt.Errorf("resolve project root: %w", err)
	}
	layout := Layout{Root: canonical}
	if len(linkedRoots) == 0 {
		return layout, nil
	}
	prefixes := make([]string, 0, len(linkedRoots))
	for _, entry := range linkedRoots {
		prefix, err := config.NormalizeLinkedRoot(entry)
		if err != nil {
			return Layout{}, err
		}
		prefixes = append(prefixes, prefix)
	}
	sort.Strings(prefixes)
	for index, prefix := range prefixes {
		if index > 0 && isUnder(prefix, prefixes[index-1]) {
			return Layout{}, fmt.Errorf(
				"linked_roots: %q is nested inside %q", prefix, prefixes[index-1],
			)
		}
		link, err := resolveLink(canonical, prefix)
		if err != nil {
			return Layout{}, err
		}
		layout.Links = append(layout.Links, link)
	}
	return layout, nil
}

// resolveLink proves that one configured prefix names a directory that can be
// walked safely, and canonicalizes its target.
func resolveLink(root string, prefix string) (Link, error) {
	parent := filepath.Dir(filepath.Join(root, filepath.FromSlash(prefix)))
	if parent != root {
		resolvedParent, err := filepath.EvalSymlinks(parent)
		if err != nil {
			return Link{}, fmt.Errorf("linked_roots: resolve %q: %w", prefix, err)
		}
		if !within(root, resolvedParent) {
			return Link{}, fmt.Errorf(
				"linked_roots: %q sits under a directory that leaves the project root", prefix,
			)
		}
	}
	target, err := canonicalDirectory(filepath.Join(root, filepath.FromSlash(prefix)))
	if err != nil {
		return Link{}, fmt.Errorf("linked_roots: resolve %q: %w", prefix, err)
	}
	if within(target, root) {
		return Link{}, fmt.Errorf(
			"linked_roots: %q resolves to %s, which contains the project root", prefix, target,
		)
	}
	return Link{Prefix: prefix, Target: target}, nil
}

// Allows reports whether a project-relative path may resolve to resolved. A
// path stays inside the project root unless it lives under a trusted link, in
// which case it must stay inside that link's target.
func (l Layout) Allows(relative string, resolved string) bool {
	relative = filepath.ToSlash(relative)
	for _, link := range l.Links {
		if isUnder(relative, link.Prefix) {
			return within(link.Target, resolved)
		}
	}
	return within(l.Root, resolved)
}

// Walk visits every entry of the logical project tree except the root itself,
// in lexical order, descending into trusted links at the position they occupy.
//
// Entries are classified so that callers never have to resolve a link
// themselves: a symbolic link to a regular file reports a regular file, a
// trusted directory link reports a directory, and every other symbolic link to
// a directory reports fs.ModeSymlink|fs.ModeDir, for which UnfollowedLink
// returns true. A reclassified entry still carries the link's own Info, so a
// caller that needs the target's metadata stats the path itself. Returning
// fs.SkipDir from visit skips a directory, including a trusted link's whole
// subtree.
func (l Layout) Walk(visit func(relative string, entry fs.DirEntry) error) error {
	return l.walkTree(l.Root, "", visit, true)
}

func (l Layout) walkTree(
	base string,
	prefix string,
	visit func(relative string, entry fs.DirEntry) error,
	followLinks bool,
) error {
	return filepath.WalkDir(base, func(filename string, entry fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		relative, err := filepath.Rel(base, filename)
		if err != nil {
			return err
		}
		relative = filepath.ToSlash(relative)
		if relative == "." {
			return nil
		}
		if prefix != "" {
			relative = prefix + "/" + relative
		}
		if entry.Type()&fs.ModeSymlink == 0 {
			return visit(relative, entry)
		}
		if followLinks {
			if link, trusted := l.link(relative); trusted {
				if err := visit(relative, directoryEntry{DirEntry: entry}); err != nil {
					if errors.Is(err, fs.SkipDir) {
						return nil
					}
					return err
				}
				return l.walkTree(link.Target, relative, visit, false)
			}
		}
		info, err := os.Stat(filename)
		switch {
		case err != nil:
			// A dangling or unreadable link names no file. It is reported as the
			// link it is, and a caller that wants regular files skips it.
			return visit(relative, entry)
		case info.IsDir():
			return visit(relative, unfollowedEntry{DirEntry: entry})
		case info.Mode().IsRegular():
			// A promoted entry is one a caller will read, so the target has to be
			// inside the root that authorizes this path. A link that leaves it
			// stays a link: a caller reading regular files skips it, and one
			// fingerprinting the project still reports it as unauthorized.
			resolved, resolveErr := filepath.EvalSymlinks(filename)
			if resolveErr != nil || !l.Allows(relative, resolved) {
				return visit(relative, entry)
			}
			return visit(relative, regularEntry{DirEntry: entry})
		default:
			return visit(relative, entry)
		}
	})
}

// UnfollowedLinks walks the project and returns, in lexical order, every
// directory link the walk did not follow and the project does not exclude,
// using the same exclusion globs as discovery.
//
// This is a metadata-only walk, deliberately separate from discovery: adding a
// link changes no file content, so a discovery result keyed on content identity
// would report yesterday's links. A caller that must not omit a suite silently
// asks here, on every command.
func (l Layout) UnfollowedLinks(exclude []string) ([]string, error) {
	links := make([]string, 0)
	err := l.Walk(func(relative string, entry fs.DirEntry) error {
		if pathglob.MatchesAny(relative+"/placeholder", exclude) {
			if entry.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if UnfollowedLink(entry) {
			links = append(links, relative)
		}
		return nil
	})
	if err != nil {
		return nil, fmt.Errorf("walk project for directory links: %w", err)
	}
	sort.Strings(links)
	return links, nil
}

func (l Layout) link(relative string) (Link, bool) {
	for _, candidate := range l.Links {
		if candidate.Prefix == relative {
			return candidate, true
		}
	}
	return Link{}, false
}

// UnfollowedLink reports whether an entry handed to a Walk visitor is a
// symbolic link to a directory that the project does not trust.
func UnfollowedLink(entry fs.DirEntry) bool {
	const linkedDirectory = fs.ModeSymlink | fs.ModeDir
	return entry.Type()&linkedDirectory == linkedDirectory
}

type directoryEntry struct{ fs.DirEntry }

func (e directoryEntry) IsDir() bool       { return true }
func (e directoryEntry) Type() fs.FileMode { return fs.ModeDir }

type unfollowedEntry struct{ fs.DirEntry }

func (e unfollowedEntry) Type() fs.FileMode { return fs.ModeSymlink | fs.ModeDir }

type regularEntry struct{ fs.DirEntry }

func (e regularEntry) Type() fs.FileMode { return 0 }

func canonicalDirectory(name string) (string, error) {
	absolute, err := filepath.Abs(name)
	if err != nil {
		return "", err
	}
	resolved, err := filepath.EvalSymlinks(absolute)
	if err != nil {
		return "", err
	}
	info, err := os.Stat(resolved)
	if err != nil {
		return "", err
	}
	if !info.IsDir() {
		return "", errors.New("not a directory")
	}
	return filepath.Clean(resolved), nil
}

// within reports whether name is base or sits beneath it.
func within(base string, name string) bool {
	relative, err := filepath.Rel(base, name)
	if err != nil {
		return false
	}
	return relative == "." || (relative != ".." &&
		!strings.HasPrefix(relative, ".."+string(filepath.Separator)))
}

// isUnder reports whether a slash path is base or sits beneath it.
func isUnder(name string, base string) bool {
	return name == base || strings.HasPrefix(name, base+"/")
}
