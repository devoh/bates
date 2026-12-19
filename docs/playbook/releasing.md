# Releasing

Bates is released by tagging `master`. Each release has a section in
[`CHANGELOG.md`](../CHANGELOG.md), a `vX.Y.Z` tag, and a GitHub
release whose notes are that section. Installing is still building
from source, so a release ships no binaries.

## Changelog Entries

Every user-facing change adds an entry under `## [Unreleased]` in the
same commit or pull request as the change. An entry is written for
someone running Bates, not copied from the commit subject: say what
changed for them, not how it was built.

File each entry under one of Keep a Changelog's headings: `Added`,
`Changed`, `Deprecated`, `Removed`, `Fixed`, or `Security`. Leave out
changes nobody running Bates would notice, such as refactors, tests,
and CI.

## Versions

Before 1.0, bump the minor version for new features or breaking
changes, and the patch version for fixes only. The version lives in
`source/mix.exs`; the `batesd` release takes it from there.

## Cutting a Release

From an up-to-date `master` with CI passing:

1. In `CHANGELOG.md`, rename `## [Unreleased]` to
   `## [X.Y.Z] - YYYY-MM-DD` and add a new, empty `## [Unreleased]`
   above it. Update the comparison links at the bottom.
2. Set `version` in `source/mix.exs` to `X.Y.Z`.
3. Commit both as `Release X.Y.Z`.
4. Tag and push:

   ```bash
   git tag -s vX.Y.Z -m "Bates X.Y.Z"
   git push origin master vX.Y.Z
   ```

5. Publish the GitHub release with the section's entries as its notes:

   ```bash
   awk '/^## \[X.Y.Z\]/ { found = 1; next } /^(## )?\[/ { found = 0 } found' \
     CHANGELOG.md | gh release create vX.Y.Z --title X.Y.Z --notes-file -
   ```
