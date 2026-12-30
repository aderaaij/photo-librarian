#!/bin/bash
# Builds the copy of Photo Librarian that other people can open: a Release build signed with
# a Developer ID certificate, notarised by Apple, stapled, and zipped.
#
#     Tools/release.sh                 # build, sign, check, notarise, staple, zip
#     Tools/release.sh --no-notarize   # the same, without sending anything to Apple
#
# It needs, once on the Mac that makes releases:
#   - a "Developer ID Application" certificate in the keychain (made on developer.apple.com >
#     Certificates, from a request Keychain Access writes; only the account holder can), and
#   - the notary service's credentials under a keychain profile:
#         xcrun notarytool store-credentials photo-librarian-notary \
#             --apple-id <the account's Apple ID> --team-id <the team's id>
#     which asks for an app-specific password (account.apple.com > Sign-In and Security).
#
# Environment:
#   SIGN_IDENTITY      the certificate's name, or the start of it (default "Developer ID
#                      Application").
#   NOTARY_PROFILE     the keychain profile (default "photo-librarian-notary").
#   RELEASE_DIR        where it all goes (default build/Release).
#   BUILD_NUMBER       the build number (default: the number of commits it's built from).
#   UPDATE_FEED_URL    where this copy looks for updates, with UPDATE_PUBLIC_KEY, the key
#                      their signatures are checked with (default: both as in
#                      Tools/release-settings.sh). Set to nothing, the copy never looks.
#
# What comes out is PhotoLibrarian-<version>.zip in RELEASE_DIR, beside the archive, which
# keeps the debug symbols for that build, and a .commit file that says what it was built
# from. Tools/publish.sh gives it out. It builds in folders of its own, and never touches the
# installed app, its data, or the build a development run uses.

set -euo pipefail
cd "$(dirname "$0")/.."
. Tools/release-settings.sh

IDENTITY="${SIGN_IDENTITY:-Developer ID Application}"
PROFILE="${NOTARY_PROFILE:-photo-librarian-notary}"
OUT="${RELEASE_DIR:-build/Release}"
FEED="${UPDATE_FEED_URL-$FEED_URL}"
PUBLIC_KEY="${UPDATE_PUBLIC_KEY-$FEED_PUBLIC_KEY}"
NOTARIZE=yes

for argument in "$@"; do
    case "$argument" in
        --no-notarize) NOTARIZE=no ;;
        -h|--help) sed -n '2,/^$/p' "$0" | sed -e 's/^# \{0,1\}//' -e 's/^#$//'; exit 0 ;;
        *) echo "release: unknown argument: $argument" >&2; exit 64 ;;
    esac
done

step() { printf '\n== %s\n' "$*"; }
fail() { echo "release: $*" >&2; exit 1; }

# What can stop a release is asked before anything is built.

case "$IDENTITY" in
    "Developer ID Application"*) ;;
    *) fail "a copy for other Macs is signed with a Developer ID Application certificate, and
SIGN_IDENTITY is \"$IDENTITY\"." ;;
esac

identities=$(security find-identity -v -p codesigning)
case "$identities" in
    *"\"$IDENTITY"*) ;;
    *) fail "no \"$IDENTITY\" certificate in the keychain. Make one on developer.apple.com >
Certificates, Identifiers & Profiles > Certificates > +, from a request Keychain Access writes
(Certificate Assistant > Request a Certificate From a Certificate Authority), and add it to
the login keychain." ;;
esac

if [ -n "$FEED" ] && [ -z "$PUBLIC_KEY" ]; then
    fail "UPDATE_FEED_URL is given without UPDATE_PUBLIC_KEY: a copy that looks for updates
has to be able to check who signed them."
fi

if [ "$NOTARIZE" = yes ]; then
    xcrun notarytool history --keychain-profile "$PROFILE" > /dev/null 2>&1 \
        || fail "the notary service didn't take the keychain profile \"$PROFILE\". A locked screen
closes the keychain it's kept in: unlock the Mac and run this again. If there's none yet, store it with:
    xcrun notarytool store-credentials $PROFILE --apple-id <Apple ID> --team-id <team id>"
fi

command -v xcodegen > /dev/null || fail "xcodegen isn't installed (see the README)"

TEAM=$(sed -n 's/^ *DEVELOPMENT_TEAM: *//p' project.yml | head -1)
[ -n "$TEAM" ] || fail "project.yml names no DEVELOPMENT_TEAM"

# The build number is how many commits the build stands on, so it only ever goes up: it's
# what tells an updater which of two builds is the newer. The version people read is
# MARKETING_VERSION in project.yml.
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD)}"

# What it's built from is written beside the zip, read now: a build changes files in the
# checkout itself (Package.resolved). publish.sh gives out only a build of what main is at.
COMMIT=$(git rev-parse HEAD)
step "Building $(git rev-parse --short HEAD) as build $BUILD_NUMBER"
if [ -n "$(git status --porcelain)" ]; then
    COMMIT="$COMMIT with changes that aren't committed"
    echo "   with changes that aren't committed: not a build to give anyone"
fi

ARCHIVE="$OUT/PhotoLibrarian.xcarchive"
STAGING="$OUT/staging"
LOG="$OUT/xcodebuild.log"
rm -rf "$ARCHIVE" "$STAGING"
mkdir -p "$OUT" "$STAGING"

xcodegen generate --quiet

# Archived as any build is, signed for development. The packages come without asking the
# keychain for a password: they're public, and the question waits for someone to answer it.
xcodebuild archive \
    -project PhotoLibrarian.xcodeproj -scheme PhotoLibrarian -configuration Release \
    -destination 'generic/platform=macOS' \
    -derivedDataPath build/ReleaseDerivedData \
    -packageAuthorizationProvider netrc \
    -archivePath "$ARCHIVE" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    UPDATE_FEED_URL="$FEED" \
    UPDATE_PUBLIC_KEY="$PUBLIC_KEY" \
    > "$LOG" 2>&1 \
    || { tail -40 "$LOG" >&2; fail "the build failed. The whole log is $LOG"; }

# Exported for other Macs: Xcode signs the app again with the Developer ID certificate, and
# with it everything inside, photolib and the helpers Sparkle brings. It keeps the hardened
# runtime, adds the timestamp the notary service asks for, and takes out get-task-allow,
# which is there for debugging and which the notary service refuses.
OPTIONS="$OUT/ExportOptions.plist"
cat > "$OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>developer-id</string>
    <key>signingStyle</key><string>manual</string>
    <key>signingCertificate</key><string>$IDENTITY</string>
    <key>teamID</key><string>$TEAM</string>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$STAGING" \
    -exportOptionsPlist "$OPTIONS" >> "$LOG" 2>&1 \
    || { tail -40 "$LOG" >&2; fail "the export failed. The whole log is $LOG"; }

APP="$STAGING/Photo Librarian.app"
[ -d "$APP" ] || fail "the export has no app in it: $STAGING"

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist")

step "Checking the signature of Photo Librarian $VERSION ($BUILD)"
codesign --verify --deep --strict "$APP" || fail "the app's signature doesn't verify"

# Every binary in the bundle, since the notary service reads each one.
problems=0
while IFS= read -r binary; do
    case "$(file -b "$binary")" in *Mach-O*) ;; *) continue ;; esac
    name="${binary#"$APP/"}"
    signature=$(codesign -dvv "$binary" 2>&1) || { echo "   $name: not signed"; problems=1; continue; }
    entitlements=$(codesign -d --entitlements - --xml "$binary" 2> /dev/null || true)
    case "$signature" in *"Authority=$IDENTITY"*) ;; *) echo "   $name: not signed with $IDENTITY"; problems=1 ;; esac
    case "$signature" in *"(runtime)"*) ;; *) echo "   $name: no hardened runtime"; problems=1 ;; esac
    case "$signature" in *"Timestamp="*) ;; *) echo "   $name: no timestamp"; problems=1 ;; esac
    case "$entitlements" in *get-task-allow*) echo "   $name: has get-task-allow"; problems=1 ;; esac
    echo "   $name: $(lipo -archs "$binary")"
done < <(find "$APP/Contents" -type f -perm -u+x)
[ "$problems" = 0 ] || fail "the notary service would refuse this build"

# A signature can verify and still be refused at launch, so the helper is run: its version
# asks nothing of any app. Never the app itself. A Release build is the real thing, and a
# second copy would work on the real archive beside the one that's installed.
"$APP/Contents/Helpers/photolib" --version > /dev/null || fail "the signed photolib doesn't run"

# Zipped the way Sparkle asks, which is also what the notary service takes.
zip_app() { ditto -c -k --sequesterRsrc --keepParent "$APP" "$1"; }

if [ "$NOTARIZE" = yes ]; then
    step "Sending it to Apple's notary service (a few minutes, usually)"
    UPLOAD="$STAGING/upload.zip"
    RESULT="$OUT/notary.json"
    zip_app "$UPLOAD"
    xcrun notarytool submit "$UPLOAD" --keychain-profile "$PROFILE" --wait \
        --output-format json > "$RESULT" || fail "the notary service couldn't be asked. See $RESULT"
    rm -f "$UPLOAD"
    status=$(plutil -extract status raw -o - "$RESULT" 2> /dev/null || echo unknown)
    if [ "$status" != Accepted ]; then
        submission=$(plutil -extract id raw -o - "$RESULT" 2> /dev/null || true)
        [ -z "$submission" ] || xcrun notarytool log "$submission" --keychain-profile "$PROFILE" >&2 || true
        fail "the notary service answered \"$status\""
    fi

    step "Stapling Apple's ticket to the app"
    xcrun stapler staple "$APP"
    xcrun stapler validate "$APP"
    spctl --assess --type execute -vv "$APP"
    ZIP="$OUT/PhotoLibrarian-$VERSION.zip"
else
    ZIP="$OUT/PhotoLibrarian-$VERSION-not-notarized.zip"
fi

rm -f "$ZIP"
zip_app "$ZIP"
echo "$COMMIT" > "${ZIP%.zip}.commit"
rm -rf "$STAGING"

step "Done"
echo "   $ZIP"
echo "   $(du -h "$ZIP" | cut -f1 | tr -d ' '), sha256 $(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
if [ -n "$FEED" ]; then
    echo "   Looks for updates at $FEED"
else
    echo "   UPDATE_FEED_URL is empty: this copy never looks for updates."
fi
if [ "$NOTARIZE" = no ]; then
    echo "   Not notarised: another Mac will refuse to open it."
fi
