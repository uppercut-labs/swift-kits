# Releasing

SwiftPM takes one version for a whole repository, from a plain `1.2.3` tag. So the packages are released together and share a version. A release only goes out after the release gate passes on the source tree, the git history and the packed source.

1. Set the new version in every package README ("Version 1.0.0.") and in the root README, and note what changed in the README of each package that did.
2. Run the full check on a Mac:

   ```sh
   ./tools/check.sh
   ./tools/check.sh --simulator
   ```

3. Pack the source from the committed tree:

   ```sh
   mkdir -p dist
   git archive --format=tar.gz --prefix=swift-kits-<version>/ -o dist/swift-kits-<version>.tar.gz HEAD
   ```

4. Run the gate on it:

   ```sh
   python tools/release_gate.py --artifact dist/swift-kits-<version>.tar.gz
   ```

   - The gate runs [`uppercut-publish-scan`](https://github.com/uppercut-labs/py-kit/tree/main/packages/uppercut-publish-scan) and `gitleaks`. They look at every file of any size, at every commit, and at the files inside the artifact.
   - The gate needs [`uv`](https://docs.astral.sh/uv/), `gitleaks` on `PATH` or in `GITLEAKS`, and `RELEASE_GATE_DENYLIST` (a private file of strings that must never ship, kept outside this repo).
   - The gate also needs `RELEASE_GATE_ALLOWED_EMAILS`, a comma-separated list of the commit author and committer emails it accepts. Any other address in the history fails the gate.
   - Exit code 0 is the only passing result.

5. Tag the commit and push the tags. `<version>` is the one SwiftPM reads. The `<name>@<version>` tags are the ones the kits catalog reads, one per package:

   ```sh
   git tag <version>
   for name in packages/*/; do git tag "$(basename "$name")@<version>"; done
   git push origin --tags
   ```

6. Refresh the kits catalog. The release is not finished until this pull request is open. Clone the site repository that builds kits.uppercut-labs.com into a new folder and run this from its root:

   ```sh
   npm ci
   git switch -c kits-catalog-swift-kits-<version>
   node --import tsx scripts/refresh-kits-catalog.ts --kits ../kits
   git add content/kits/catalog.json
   git commit -m "Refresh the kits catalog for swift-kits <version>"
   git push origin HEAD
   gh pr create --fill
   ```

Releases are made from a maintainer machine. This repository does not use hosted CI for publishing.
