package config

import (
	"bytes"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"time"

	"github.com/cafecito-games/gdtest/internal/cache"
)

// UserFilename is the user-level resource-policy configuration filename.
const UserFilename = "config.json"

// MinimumCacheAge is the shortest supportable cache retention age. Retention
// measures age from last use, and a hit only refreshes an entry's recency once
// per cache.RecencyGrace, so a shorter age would expire entries that are still
// being used on every run.
const MinimumCacheAge = 10 * cache.RecencyGrace

// User is the user-scoped daemon and default-executable policy. Projects may
// request fewer resources but cannot raise these global bounds.
type User struct {
	MaxWorkers     int      `json:"max_workers"`
	MemoryBudgetMB int      `json:"memory_budget_mb"`
	WorkerMaxAge   Duration `json:"worker_max_age"`
	LogLevel       string   `json:"log_level"`
	Godot          string   `json:"godot"`

	// CacheMaxAge bounds how long a reusable analysis artifact survives
	// without being used. The cache is user-global, so a project cannot widen
	// these bounds.
	CacheMaxAge Duration `json:"cache_max_age"`
	// CacheManifestMaxAge bounds aggregate discovery manifests, which cover a
	// whole project and are superseded by any source change.
	CacheManifestMaxAge Duration `json:"cache_manifest_max_age"`
	// CacheMaxBytes caps the total size of the analysis cache. Zero leaves it
	// uncapped and bounded by age alone.
	CacheMaxBytes int64 `json:"cache_max_bytes"`
}

// UserSnapshot holds effective read-only user settings together with whether
// the user config file existed and which keys it explicitly set.
type UserSnapshot struct {
	Exists  bool
	User    User
	Present map[string]bool
}

// UserDefaults returns conservative built-in user policy.
func UserDefaults() User {
	return User{
		MaxWorkers: 4, WorkerMaxAge: Duration(30 * time.Minute),
		LogLevel: "info", Godot: "godot",
		CacheMaxAge:         Duration(7 * 24 * time.Hour),
		CacheManifestMaxAge: Duration(24 * time.Hour),
		CacheMaxBytes:       2 << 30,
	}
}

// UserPath returns the conventional per-user configuration path.
func UserPath() (string, error) {
	root, err := os.UserConfigDir()
	if err != nil {
		return "", fmt.Errorf("user configuration directory: %w", err)
	}
	return filepath.Join(root, "gdtest", UserFilename), nil
}

// LoadUser loads strict user-level configuration, or built-in defaults when
// no file exists.
func LoadUser() (User, error) {
	snapshot, err := LoadUserSnapshot()
	if err != nil {
		return User{}, err
	}
	return snapshot.User, nil
}

// LoadUserSnapshot loads strict user-level configuration and records exact key
// presence for provenance reporting without exposing raw home paths.
func LoadUserSnapshot() (UserSnapshot, error) {
	filename, err := UserPath()
	if err != nil {
		return UserSnapshot{}, err
	}
	return loadUserFileSnapshot(filename)
}

func loadUserFile(filename string) (User, error) {
	snapshot, err := loadUserFileSnapshot(filename)
	if err != nil {
		return User{}, err
	}
	return snapshot.User, nil
}

func loadUserFileSnapshot(filename string) (UserSnapshot, error) {
	info, err := os.Lstat(filename)
	switch {
	case errors.Is(err, fs.ErrNotExist):
		return UserSnapshot{
			Exists:  false,
			User:    UserDefaults(),
			Present: map[string]bool{},
		}, nil
	case err != nil:
		return UserSnapshot{}, &IOError{Op: "read", Target: filename, Err: err}
	case info.Mode()&fs.ModeSymlink != 0:
		return UserSnapshot{}, &UnsafeTargetError{
			Target: UserFilename,
			Reason: "refusing to read user configuration through a symbolic link",
		}
	case !info.Mode().IsRegular():
		return UserSnapshot{}, &UnsafeTargetError{
			Target: UserFilename,
			Reason: "user configuration path exists and is not a regular file",
		}
	case info.Size() > MaxConfigBytes:
		return UserSnapshot{}, &IOError{
			Op:     "read",
			Target: filename,
			Err:    fmt.Errorf("configuration size %d bytes exceeds maximum %d bytes", info.Size(), MaxConfigBytes),
		}
	}

	file, err := os.Open(filename)
	if err != nil {
		return UserSnapshot{}, &IOError{Op: "read", Target: filename, Err: err}
	}
	defer func() { _ = file.Close() }()

	openedInfo, err := file.Stat()
	if err != nil {
		return UserSnapshot{}, &IOError{Op: "read", Target: filename, Err: err}
	}
	if !openedInfo.Mode().IsRegular() {
		return UserSnapshot{}, &UnsafeTargetError{
			Target: UserFilename,
			Reason: "user configuration path is not a regular file",
		}
	}
	if !os.SameFile(info, openedInfo) {
		return UserSnapshot{}, &UnsafeTargetError{
			Target: UserFilename,
			Reason: "user configuration target changed while opening",
		}
	}
	data, err := readBounded(file, MaxConfigBytes)
	if err != nil {
		return UserSnapshot{}, &IOError{Op: "read", Target: filename, Err: err}
	}

	user, present, err := decodeUserBytes(data)
	if err != nil {
		return UserSnapshot{}, fmt.Errorf("load %s: %w", filename, err)
	}
	return UserSnapshot{
		Exists:  true,
		User:    user,
		Present: present,
	}, nil
}

func decodeUserBytes(data []byte) (User, map[string]bool, error) {
	if len(data) > MaxConfigBytes {
		return User{}, nil, fmt.Errorf("user configuration size %d bytes exceeds maximum %d bytes", len(data), MaxConfigBytes)
	}
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 {
		return User{}, nil, errors.New("user configuration must be a JSON object")
	}
	if err := rejectDuplicateJSONKeys(trimmed); err != nil {
		return User{}, nil, err
	}
	fields, err := decodeExactObjectFields(trimmed, "user configuration")
	if err != nil {
		return User{}, nil, err
	}

	result := UserDefaults()
	present := make(map[string]bool, len(fields))
	for _, key := range sortedRawKeys(fields) {
		rawValue := fields[key]
		switch key {
		case "max_workers":
			value, decodeErr := decodeStrictInt("max_workers", rawValue)
			if decodeErr != nil {
				return User{}, nil, &FieldError{Field: "max_workers", Err: decodeErr}
			}
			result.MaxWorkers = value
			present["max_workers"] = true
		case "memory_budget_mb":
			value, decodeErr := decodeStrictInt("memory_budget_mb", rawValue)
			if decodeErr != nil {
				return User{}, nil, &FieldError{Field: "memory_budget_mb", Err: decodeErr}
			}
			result.MemoryBudgetMB = value
			present["memory_budget_mb"] = true
		case "worker_max_age":
			value, decodeErr := decodeStrictDuration("worker_max_age", rawValue)
			if decodeErr != nil {
				return User{}, nil, &FieldError{Field: "worker_max_age", Err: decodeErr}
			}
			result.WorkerMaxAge = value
			present["worker_max_age"] = true
		case "log_level":
			value, decodeErr := decodeStrictString("log_level", rawValue)
			if decodeErr != nil {
				return User{}, nil, &FieldError{Field: "log_level", Err: decodeErr}
			}
			result.LogLevel = value
			present["log_level"] = true
		case "godot":
			value, decodeErr := decodeStrictString("godot", rawValue)
			if decodeErr != nil {
				return User{}, nil, &FieldError{Field: "godot", Err: decodeErr}
			}
			result.Godot = value
			present["godot"] = true
		case "cache_max_age":
			value, decodeErr := decodeStrictDuration("cache_max_age", rawValue)
			if decodeErr != nil {
				return User{}, nil, &FieldError{Field: "cache_max_age", Err: decodeErr}
			}
			result.CacheMaxAge = value
			present["cache_max_age"] = true
		case "cache_manifest_max_age":
			value, decodeErr := decodeStrictDuration("cache_manifest_max_age", rawValue)
			if decodeErr != nil {
				return User{}, nil, &FieldError{Field: "cache_manifest_max_age", Err: decodeErr}
			}
			result.CacheManifestMaxAge = value
			present["cache_manifest_max_age"] = true
		case "cache_max_bytes":
			value, decodeErr := decodeStrictInt64("cache_max_bytes", rawValue)
			if decodeErr != nil {
				return User{}, nil, &FieldError{Field: "cache_max_bytes", Err: decodeErr}
			}
			result.CacheMaxBytes = value
			present["cache_max_bytes"] = true
		default:
			return User{}, nil, &FieldError{
				Field:   key,
				Message: fmt.Sprintf("unknown field %q", key),
			}
		}
	}
	if err := result.Validate(); err != nil {
		return User{}, nil, err
	}
	return result, present, nil
}

// Validate rejects unsafe or nonsensical global policy.
func (c User) Validate() error {
	if c.MaxWorkers < 1 {
		return &FieldError{Field: "max_workers", Message: "max_workers must be positive"}
	}
	if c.MemoryBudgetMB < 0 {
		return &FieldError{Field: "memory_budget_mb", Message: "memory_budget_mb must be non-negative"}
	}
	if time.Duration(c.WorkerMaxAge) <= 0 {
		return &FieldError{Field: "worker_max_age", Message: "worker_max_age must be positive"}
	}
	if c.Godot == "" {
		return &FieldError{Field: "godot", Message: "godot must not be empty"}
	}
	if time.Duration(c.CacheMaxAge) <= 0 {
		return &FieldError{Field: "cache_max_age", Message: "cache_max_age must be positive"}
	}
	if time.Duration(c.CacheMaxAge) < MinimumCacheAge {
		return &FieldError{Field: "cache_max_age", Message: fmt.Sprintf("cache_max_age must be at least %s", MinimumCacheAge)}
	}
	if time.Duration(c.CacheManifestMaxAge) <= 0 {
		return &FieldError{Field: "cache_manifest_max_age", Message: "cache_manifest_max_age must be positive"}
	}
	if time.Duration(c.CacheManifestMaxAge) < MinimumCacheAge {
		return &FieldError{Field: "cache_manifest_max_age", Message: fmt.Sprintf("cache_manifest_max_age must be at least %s", MinimumCacheAge)}
	}
	if c.CacheMaxBytes < 0 {
		return &FieldError{Field: "cache_max_bytes", Message: "cache_max_bytes must be non-negative"}
	}
	switch c.LogLevel {
	case "debug", "info", "warn", "error":
		return nil
	default:
		return &FieldError{Field: "log_level", Message: fmt.Sprintf("log_level %q must be debug, info, warn, or error", c.LogLevel)}
	}
}
