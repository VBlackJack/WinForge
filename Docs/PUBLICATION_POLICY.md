# Publication Policy

[Français](PUBLICATION_POLICY.fr.md)

## Languages

English is the default language for README files, documentation, changelogs, and release notes. Keep French translations in separate files beside their English sources, using the `.fr.md` suffix, for example `README.md` and `README.fr.md`.

Add reciprocal language links and update both versions together. Keep commands, identifiers, paths, version numbers, and checksums identical across translations. Label links to pages available only in English in the French documentation.

## Release Notes

For each future release, prepare `Docs/releases/<tag>.md` and `Docs/releases/<tag>.fr.md`. Use the English file as the GitHub release body. Attach the French file as a separate release asset and link to that asset from the English body. Do not combine both languages into one release body.

Check both files against the same release tag, changes, artifacts, and checksums before publication. Existing historical release notes are not retroactively translated by this convention.

## Release Procedure

`<version>` is the value of `Config/version.json`. The tag is `v<version>`.

1. Run the `Catalog Freshness Check` workflow on `main` with `bypass_cache` ticked, so that no cached result is reused, and read its report. It fails when a source is broken.
2. Set the version with `.\Tools\Update-CalendarVersion.ps1`, then `.\Tools\Update-ManifestVersions.ps1`. These scripts change no document.
3. Update by hand the version in the README files, user guides, documentation index and test readme, including the ZIP names.
4. Update `CHANGELOG.md` and write the two release notes files. In `Docs/RELEASE_VALIDATION.md` and its French version, move the previous version to a historical section and record the results already obtained. The acceptance of the tag package does not exist yet: in place of its result, write that it is published with the GitHub release.
5. Run `.\Tools\Verify-VersionConsistency.ps1`.
6. Merge into `main` and wait for CI. The package contains `Docs/`: what is written after the tag is not in it.
7. Push the tag `v<version>` on the merged commit and wait for its CI run. CI checks the tag, builds the package and publishes nothing.
8. Start the `Release acceptance` workflow by hand with the run id of the tag run (the number at the end of its address) and the artifact name `WinForge_v<version>`. The `main` run builds a different archive: accepting it proves nothing for the tag.
9. Download the artifact of the tag run within 30 days. The download is a ZIP with the same name as the ZIP it contains: extract it once to get `WinForge_v<version>.zip` and `WinForge_v<version>.zip.sha256`.
10. Create a draft GitHub release on the tag, with the English notes as body. Attach the ZIP, the `.sha256` file and the French notes.
11. Add the result of step 8 to the draft release notes. Record it in `Docs/RELEASE_VALIDATION.md` and its French version on `main`; this change is after the tag, so it is not in the package.
12. Confirm that an upgrade keeps settings and profiles. The application acceptance of step 8 does it on the disposable machine, from the latest published release: read the result of its upgrade test, and check that `package-identity.json` holds the SHA256 of the attached ZIP and `previous-version.json` the release you expect to be upgraded from.
13. Publish the draft once every check has passed. Otherwise leave it as a draft.

## Editorial Rules

- Use plain punctuation: no em dash or en dash, no curly quotes or apostrophes, no single-character ellipsis, no non-breaking space, and no oe or ae ligature.
- Describe the product and verified behavior without tool attribution, generation credits, or process transcripts.
- Use English commit messages and repository descriptions.
- Keep GitHub topics specific to implemented features and technologies; review them when the project scope changes.

## Review

Before publication, verify language links, relative paths, translation consistency, version references, typography, and release asset links. Documentation changes do not by themselves authorize a release or a rewrite of Git history.
