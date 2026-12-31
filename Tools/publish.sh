#!/bin/bash
# Gives a release out. The zip release.sh made becomes a GitHub release, with the feed that
# tells the copies already out there about it. The site's /download and /appcast.xml lead to
# the newest release, so nothing else has to change.
#
#     Tools/publish.sh             # publish build/Release/PhotoLibrarian-<version>.zip
#     Tools/publish.sh --dry-run   # every check, and the feed, with nothing published
#
# Before it: Tools/release.sh, run on the commit main is at on GitHub with nothing
# uncommitted, and docs/releases/<version>.md, which says what's new for the people who use
# the app. It's shown in the update's window and on the release's page.
#
# It needs, once on the Mac that makes releases:
#   - the key updates are signed with, in the login keychain (Sparkle's generate_keys; the
#     public half is in Tools/release-settings.sh). Keep a copy somewhere safe
#     (generate_keys -x <file>): a lost one has to be replaced by a release that brings a
#     new key, which copies take only while the Developer ID signature is still the same.
#   - gh, signed in to an account that can make releases in the repository.
#   - the site deployed (cd Site && npx wrangler@4 deploy).
#
# Nothing is published until every check has passed. The release is made as a draft and only
# then made public, so one that's half made is never the newest.

set -euo pipefail
cd "$(dirname "$0")/.."
. Tools/release-settings.sh

OUT="${RELEASE_DIR:-build/Release}"
DRY=no

for argument in "$@"; do
    case "$argument" in
        --dry-run) DRY=yes ;;
        -h|--help) sed -n '2,/^$/p' "$0" | sed -e 's/^# \{0,1\}//' -e 's/^#$//'; exit 0 ;;
        *) echo "publish: unknown argument: $argument" >&2; exit 64 ;;
    esac
done

step() { printf '\n== %s\n' "$*"; }
fail() { echo "publish: $*" >&2; exit 1; }
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist" 2> /dev/null || true; }

VERSION=$(sed -n 's/^ *MARKETING_VERSION: *"\{0,1\}\([^"]*\)"\{0,1\} *$/\1/p' project.yml | head -1)
[ -n "$VERSION" ] || fail "project.yml names no MARKETING_VERSION"
TAG="v$VERSION"
ZIP="$OUT/PhotoLibrarian-$VERSION.zip"
NOTES="docs/releases/$VERSION.md"
WORK="$OUT/publish"
SPARKLE="build/ReleaseDerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin"
ASSET="https://github.com/$REPOSITORY/releases/download/$TAG/PhotoLibrarian.zip"

step "Checking Photo Librarian $VERSION"

[ -f "$ZIP" ] || fail "there's no $ZIP. Tools/release.sh makes it."
[ -s "$NOTES" ] || fail "there's no $NOTES: what's new in $VERSION, for the people who use it."
[ -x "$SPARKLE/generate_appcast" ] || fail "Sparkle's tools aren't in $SPARKLE. Tools/release.sh fetches them."
command -v gh > /dev/null || fail "gh isn't installed"
gh auth status > /dev/null 2>&1 || fail "gh isn't signed in (gh auth login)"

# The zip itself is looked at, not what release.sh said about it. The copy unpacked for
# that is never opened: a Release build is the real app.
rm -rf "$WORK"
mkdir -p "$WORK/app" "$WORK/feed"
ditto -x -k "$ZIP" "$WORK/app"
APP="$WORK/app/Photo Librarian.app"
[ -d "$APP" ] || fail "$ZIP has no Photo Librarian.app in it"
BUILD=$(plist CFBundleVersion)
[ "$(plist CFBundleShortVersionString)" = "$VERSION" ] \
    || fail "$ZIP holds version $(plist CFBundleShortVersionString), and project.yml says $VERSION. Build it again."
[ "$(plist SUFeedURL)" = "$FEED_URL" ] \
    || fail "the copy in $ZIP looks for updates at \"$(plist SUFeedURL)\", not $FEED_URL: it would never hear of the next one."
[ "$(plist SUPublicEDKey)" = "$FEED_PUBLIC_KEY" ] \
    || fail "the copy in $ZIP checks updates with another key than Tools/release-settings.sh has: it could never be updated."
xcrun stapler validate "$APP" > /dev/null 2>&1 \
    || fail "the copy in $ZIP carries no ticket from Apple. Tools/release.sh, without --no-notarize, gets it one."
spctl --assess --type execute "$APP" 2> /dev/null || fail "Gatekeeper refuses the copy in $ZIP"
rm -rf "$WORK/app"
echo "   $ZIP: build $BUILD, notarised, looks for updates at $FEED_URL"

# A release is a build of the commit main is at, and its tag goes there.
git fetch --quiet origin main || fail "GitHub couldn't be reached"
MAIN=$(git rev-parse origin/main)
SOURCE=$(cat "${ZIP%.zip}.commit" 2> /dev/null || true)
problem=""
case "$SOURCE" in
    "$MAIN") ;;
    "") problem="nothing says which commit $ZIP was built from" ;;
    *" "*) problem="$ZIP was built with changes that weren't committed" ;;
    *) problem="$ZIP was built from ${SOURCE:0:7}, and main on GitHub is at ${MAIN:0:7}" ;;
esac
if [ -n "$problem" ]; then
    [ "$DRY" = yes ] || fail "$problem. Run Tools/release.sh on main as it's pushed, and publish that."
    echo "   (dry run) not a build to give out: $problem"
else
    echo "   Built from ${MAIN:0:7}, which is where main is"
fi

if gh release view "$TAG" --repo "$REPOSITORY" > /dev/null 2>&1; then
    fail "$TAG is published already. The next release needs a new MARKETING_VERSION in project.yml."
fi

# The copies that are out ask the site, so it has to be there and lead to the releases.
LATEST="https://github.com/$REPOSITORY/releases/latest/download"
leads=$(curl -s -o /dev/null -w '%{redirect_url}' "$FEED_URL" || true)
if [ "$leads" != "$LATEST/appcast.xml" ]; then
    problem="$FEED_URL doesn't lead to the newest release's feed. Deploy the site: cd Site && npx wrangler@4 deploy"
    [ "$DRY" = yes ] || fail "$problem"
    echo "   (dry run) $problem"
fi

step "Writing the feed"

# The feed so far comes from the newest release, so earlier versions stay in it with the
# addresses they were published at.
releases=$(gh release list --repo "$REPOSITORY" --exclude-drafts --limit 1) \
    || fail "GitHub couldn't be asked for the releases so far"
if [ -n "$releases" ]; then
    gh release download --repo "$REPOSITORY" --pattern appcast.xml --dir "$WORK/feed" \
        || fail "the newest release's feed couldn't be fetched"
else
    echo "   No release yet: this is the first."
fi

# Sparkle's own tool writes the entry: the size, the signature made with the key in the
# keychain (macOS asks before it lets the tool read it), and what the app says it needs.
# The notes go in the feed itself, so there's no page of them to keep.
cp "$ZIP" "$WORK/feed/PhotoLibrarian.zip"
cp "$NOTES" "$WORK/feed/PhotoLibrarian.md"
said=$("$SPARKLE/generate_appcast" --download-url-prefix "${ASSET%PhotoLibrarian.zip}" \
    --embed-release-notes --link "$SITE/" "$WORK/feed" 2>&1) \
    || { echo "$said" >&2; fail "the feed couldn't be written"; }
echo "$said" | sed 's/^/   /'
FEED="$WORK/feed/appcast.xml"

entry="//item[*[local-name()='version']='$BUILD']/enclosure"
[ "$(xmllint --xpath "string($entry/@url)" "$FEED")" = "$ASSET" ] \
    || fail "the feed has no entry for build $BUILD at $ASSET. See $FEED"
[ -n "$(xmllint --xpath "string($entry/@*[local-name()='edSignature'])" "$FEED")" ] \
    || fail "the feed's entry for build $BUILD isn't signed: the key in the keychain isn't the one this copy checks with ($SPARKLE/generate_keys -p prints the keychain's)."
newest=$(grep -o '<sparkle:version>[0-9]*' "$FEED" | grep -o '[0-9]*$' | sort -n | tail -1)
[ "$newest" = "$BUILD" ] \
    || fail "the feed already has build $newest, newer than this one ($BUILD): no copy would take it."
echo "   $FEED"

if [ "$DRY" = yes ]; then
    step "Dry run: nothing is published"
    echo "   It would make the release $TAG at ${MAIN:0:7}, with PhotoLibrarian.zip and appcast.xml."
    exit 0
fi

step "Publishing $TAG"
gh release create "$TAG" --repo "$REPOSITORY" --target "$MAIN" --draft \
    --title "Photo Librarian $VERSION" --notes-file "$NOTES" \
    "$WORK/feed/PhotoLibrarian.zip" "$FEED" > /dev/null
gh release edit "$TAG" --repo "$REPOSITORY" --draft=false --latest > /dev/null

# Asked the way a copy of the app and a visitor would.
step "Asking $SITE for it"
tries=0
until curl -fsSL "$FEED_URL" 2> /dev/null | cmp -s - "$FEED"; do
    tries=$((tries + 1))
    [ "$tries" -lt 10 ] || fail "$TAG is published, but $FEED_URL doesn't give its feed. Look at the release's page."
    sleep 3
done
size=$(curl -fsSL -o /dev/null -w '%{size_download}' "$SITE/download")
[ "$size" = "$(stat -f %z "$ZIP")" ] \
    || fail "$TAG is published, but $SITE/download gave $size bytes, which isn't the zip."

step "Done"
echo "   https://github.com/$REPOSITORY/releases/tag/$TAG"
echo "   $SITE/download gives Photo Librarian $VERSION, and $FEED_URL offers it to the copies that are out."
