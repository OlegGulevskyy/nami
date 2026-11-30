#!/bin/zsh
# Release from this Mac: build, notarize, publish on GitHub, and advance the update feed.
# Uses the Developer ID certificate, the nami-notary profile, and the Sparkle key in Keychain.
set -euo pipefail
NAMI_PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$NAMI_PROJECT_DIR"
if (( $# > 1 )) || [[ "${1:-}" == -* ]]; then
  print 'Usage: ./Scripts/release.sh [VERSION]'
  print 'Without VERSION, releases the next patch version. Environment:'
  print '  NOTES="..."  release notes (default: commit subjects since the last release)'
  print '  TEST=1       run the full test suite first'
  [[ "${1:-}" == "--help" ]] && exit 0
  exit 1
fi
NAMI_REQUESTED_VERSION="${1:-${VERSION:-}}"

step() { print -P "%B==> $1%b  (${SECONDS}s)"; }

step 'Checking the commit to release'
[[ -z "$(git status --porcelain -- .)" ]] || {
  print -u2 'apps/macos has uncommitted changes. Commit them first: a release builds exactly what it tags.'; exit 1
}
gh auth status > /dev/null 2>&1 || { print -u2 'Sign in to GitHub first: gh auth login'; exit 1; }
git fetch --quiet --tags origin master
git merge-base --is-ancestor HEAD origin/master || {
  print -u2 'This commit is not on GitHub master yet. Push it first.'; exit 1
}
NAMI_RELEASED_HERE="$(git tag --points-at HEAD --list 'v[0-9]*')"
[[ -z "$NAMI_RELEASED_HERE" ]] || { print -u2 "Nothing new: this commit is already ${NAMI_RELEASED_HERE//$'\n'/, }."; exit 1; }
NAMI_PLAN="$(python3 Scripts/github_release.py plan "$NAMI_REQUESTED_VERSION")"
read -r NAMI_TAG NAMI_BUILD_NUMBER <<< "$NAMI_PLAN"
NAMI_VERSION="${NAMI_TAG#v}"
print "Releasing $NAMI_TAG (build $NAMI_BUILD_NUMBER) from $(git rev-parse --short HEAD)"

if [[ -n "${TEST:-}" && "${TEST}" != 0 ]]; then
  step 'Running tests'
  python3 -m unittest discover -s Scripts -p 'test_*.py'
  swift test --no-parallel
  python3 Scripts/smoke.py
fi

mkdir -p .build/updates
NAMI_NOTES="$NAMI_PROJECT_DIR/.build/updates/$NAMI_TAG-notes.md"
if [[ -n "${NOTES:-}" ]]; then
  print -r -- "$NOTES" > "$NAMI_NOTES"
else
  NAMI_PREVIOUS_TAG="$(git describe --tags --abbrev=0 --match 'v[0-9]*' HEAD 2>/dev/null || true)"
  git log --no-merges -n 30 --format='- %s' ${NAMI_PREVIOUS_TAG:+$NAMI_PREVIOUS_TAG..}HEAD -- . \
    | { grep -v '^- Prepare v' || true; } > "$NAMI_NOTES"
  [[ -s "$NAMI_NOTES" ]] || print 'Small fixes and improvements.' > "$NAMI_NOTES"
fi

step 'Building, signing, and notarizing'
export NAMI_VERSION NAMI_BUILD_NUMBER
./Scripts/distribute.sh

step 'Signing the update'
# Nothing was published from an earlier attempt at this tag, so its prepared files can go.
rm -rf ".build/updates/$NAMI_TAG-$NAMI_BUILD_NUMBER"
./Scripts/prepare-update.sh

step 'Publishing'
gh release create "$NAMI_TAG" --repo OlegGulevskyy/nami --target "$(git rev-parse HEAD)" \
  --title "Nami $NAMI_VERSION" --notes-file "$NAMI_NOTES"
if ! NAMI_RELEASE_TAG="$NAMI_TAG" python3 Scripts/github_release.py publish; then
  print -u2 "The release exists but its update was not published. Retry with:"
  print -u2 "  cd apps/macos && NAMI_RELEASE_TAG=$NAMI_TAG NAMI_BUILD_NUMBER=$NAMI_BUILD_NUMBER python3 Scripts/github_release.py publish"
  exit 1
fi
git fetch --quiet --tags origin
step "Released $NAMI_TAG. Check for Updates in Nami now offers it."
print "https://github.com/OlegGulevskyy/nami/releases/tag/$NAMI_TAG"
