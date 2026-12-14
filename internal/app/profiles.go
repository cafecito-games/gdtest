package app

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"

	"github.com/cafecito-games/gdtest/internal/config"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/selection"
	"github.com/spf13/cobra"
)

type profilesOptions struct {
	project string
	json    bool
}

func newProfilesCommand(streams IO, exitCode *int) *cobra.Command {
	options := profilesOptions{}
	command := &cobra.Command{
		Use:   "profiles",
		Short: "List saved test selection profiles",
		Args:  cobra.NoArgs,
		Run: func(_ *cobra.Command, _ []string) {
			*exitCode = listProfiles(options, streams)
		},
	}
	addProjectFlag(command, &options.project)
	command.Flags().BoolVar(&options.json, "json", false, "write versioned JSON profile enumeration output")
	return command
}

func listProfiles(options profilesOptions, streams IO) int {
	fail := func(code string, root string, err error) int {
		if !options.json {
			writeDiagnostic(streams.Err, "gdtest:", err)
			return ExitError
		}
		roots := sanitizeListRoots(root, options.project)
		document := model.NewProfilesErrorDocument([]model.ListDiagnostic{{
			Code:    code,
			Message: sanitizeListMessage(err.Error(), roots),
		}})
		if writeErr := writeProfilesJSON(streams, document); writeErr != nil {
			writeDiagnostic(streams.Err, "gdtest:", writeErr)
		}
		return ExitError
	}

	root, err := projectRoot(options.project)
	if err != nil {
		return fail("config.invalid", "", err)
	}
	projectConfig, err := config.Load(root)
	if err != nil {
		return fail("config.invalid", root, err)
	}
	configFingerprint, err := projectConfig.ConfigFingerprint()
	if err != nil {
		return fail("config.invalid", root, err)
	}

	if !options.json {
		for _, name := range projectConfig.ProfileNames() {
			if _, writeErr := fmt.Fprintln(streams.Out, name); writeErr != nil {
				writeDiagnostic(streams.Err, "gdtest:", writeErr)
				return ExitError
			}
		}
		return ExitOK
	}

	document := model.ProfilesDocument{
		SchemaVersion:     model.ProfilesSchemaVersion,
		Status:            model.ProfilesStatusOK,
		ConfigFingerprint: configFingerprint,
		Profiles:          projectConfig.ProfileSummaries(),
	}
	if err := writeProfilesJSON(streams, document); err != nil {
		writeDiagnostic(streams.Err, "gdtest:", err)
		return ExitError
	}
	return ExitOK
}

func writeProfilesJSON(streams IO, document model.ProfilesDocument) error {
	encoded, err := model.EncodeProfiles(document)
	if err != nil {
		return err
	}
	_, err = streams.Out.Write(encoded)
	return err
}

func resolveSelectedProfile(
	projectConfig config.Project,
	profileName string,
	profileSet bool,
) (*selection.Layer, string, error) {
	if !profileSet {
		return nil, "", nil
	}
	profile, err := projectConfig.ResolveProfile(profileName)
	if err != nil {
		return nil, "", &selection.UsageError{Message: err.Error()}
	}
	fingerprint, err := profile.Fingerprint(profileName)
	if err != nil {
		return nil, "", err
	}
	layer := &selection.Layer{
		Selectors:   profile.Selectors,
		Suites:      profile.Suites,
		SuiteIDs:    profile.SuiteIDs,
		Name:        profile.Name,
		Tags:        profile.Tags,
		ExcludeTags: profile.ExcludeTags,
		TagMatch:    profile.EffectiveTagMatch(),
	}
	return layer, fingerprint, nil
}

func listContentFingerprint(staticFingerprint string, profileFingerprint string) string {
	if profileFingerprint == "" || staticFingerprint == "" {
		return staticFingerprint
	}
	digest := sha256.New()
	_, _ = digest.Write([]byte("list-profile-v1\x00"))
	_, _ = digest.Write([]byte(staticFingerprint))
	_, _ = digest.Write([]byte{0})
	_, _ = digest.Write([]byte(profileFingerprint))
	return hex.EncodeToString(digest.Sum(nil))
}
