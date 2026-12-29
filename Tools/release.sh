#!/bin/bash
# Builds the copy of Photo Librarian that other people can open: a Release build signed with
# a Developer ID certificate, notarised by Apple, stapled, and zipped.
#
#     Tools/release.sh                 # build, sign, check, notarise, staple, zip
#     Tools/release.sh --no-notarize   # the same, without sending anything to Apple
#
# It needs, once on the Mac that makes releases:
#   - a "Developer ID Application" certificate in the keychain (Xcode > Settings > Accounts >
#     the team > Manage Certificates > +; only the account holder can make one), and
#   - the notary service's credentials under a keychain profile:
#         xcrun notarytool store-credentials photo-librarian-notary \
#             --apple-id <the account's Apple ID> --team-id <the team's id>
#     which asks for an app-specific password (account.apple.com > Sign-In and Security).
#
# Environment:
#   SIGN_IDENTITY   the certificate's name, or the start of it (default "Developer ID
#                   Application"). "Apple Development" with --no-notarize rehearses every
#                   step but Apple's on a Mac without the certificate.
#   NOTARY_PROFILE  the keychain profile (default "photo-librarian-notary").
#   RELEASE_DIR     where it all goes (default build/Release).
#
# What comes out is PhotoLibrarian-<version>.zip in RELEASE_DIR, beside the archive, which
# keeps the debug symbols for that build. It builds in folders of its own, and never touches
# the installed app, its data, or the build a development run uses.

set -euo pipefail
cd "$(dirname "$0")/.."

IDENTITY="${SIGN_IDENTITY:-Developer ID Application}"
PROFILE="${NOTARY_PROFILE:-photo-librarian-notary}"
OUT="${RELEASE_DIR:-build/Release}"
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

identities=$(security find-identity -v -p codesigning)
case "$identities" in
    *"\"$IDENTITY"*) ;;
    *) fail "no \"$IDENTITY\" certificate in the keychain. Make one in Xcode > Settings >
Accounts > the team > Manage Certificates > +, or name another with SIGN_IDENTITY." ;;
esac

if [ "$NOTARIZE" = yes ]; then
    case "$IDENTITY" in
        "Developer ID Application"*) ;;
        *) fail "Apple notarises only what a Developer ID certificate signed, and
SIGN_IDENTITY is \"$IDENTITY\". Add --no-notarize to rehearse without Apple." ;;
    esac
    xcrun notarytool history --keychain-profile "$PROFILE" > /dev/null 2>&1 \
        || fail "the notary service didn't take the keychain profile \"$PROFILE\". Store it with:
    xcrun notarytool store-credentials $PROFILE --apple-id <Apple ID> --team-id <team id>"
fi

command -v xcodegen > /dev/null || fail "xcodegen isn't installed (see the README)"

TEAM=$(sed -n 's/^ *DEVELOPMENT_TEAM: *//p' project.yml | head -1)
[ -n "$TEAM" ] || fail "project.yml names no DEVELOPMENT_TEAM"

step "Building $(git rev-parse --short HEAD)"
if [ -n "$(git status --porcelain)" ]; then
    echo "   with changes that aren't committed: not a build to give anyone"
fi

ARCHIVE="$OUT/PhotoLibrarian.xcarchive"
STAGING="$OUT/staging"
LOG="$OUT/xcodebuild.log"
rm -rf "$ARCHIVE" "$STAGING"
mkdir -p "$OUT" "$STAGING"

xcodegen generate --quiet

# Signed as it's built, every binary with the same certificate: the hardened runtime is the
# project's own setting, a timestamp is what the notary service asks for, and
# get-task-allow, which Xcode adds for debugging, is what it refuses. Settings given here
# reach the packages' targets too, which is why the team is: a package's resource bundle is
# signed like the rest, and has no team of its own.
xcodebuild archive \
    -project PhotoLibrarian.xcodeproj -scheme PhotoLibrarian -configuration Release \
    -destination 'generic/platform=macOS' \
    -derivedDataPath build/ReleaseDerivedData \
    -archivePath "$ARCHIVE" \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="$IDENTITY" \
    DEVELOPMENT_TEAM="$TEAM" \
    OTHER_CODE_SIGN_FLAGS=--timestamp \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    > "$LOG" 2>&1 \
    || { tail -40 "$LOG" >&2; fail "the build failed. The whole log is $LOG"; }

BUILT="$ARCHIVE/Products/Applications/Photo Librarian.app"
[ -d "$BUILT" ] || fail "the archive has no app in it: $ARCHIVE"
APP="$STAGING/Photo Librarian.app"
ditto "$BUILT" "$APP"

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

if [ "$NOTARIZE" = yes ]; then
    step "Sending it to Apple's notary service (a few minutes, usually)"
    UPLOAD="$STAGING/upload.zip"
    RESULT="$OUT/notary.json"
    ditto -c -k --keepParent "$APP" "$UPLOAD"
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
ditto -c -k --keepParent "$APP" "$ZIP"
rm -rf "$STAGING"

step "Done"
echo "   $ZIP"
echo "   $(du -h "$ZIP" | cut -f1 | tr -d ' '), sha256 $(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
if [ "$NOTARIZE" = no ]; then
    echo "   Not notarised: another Mac will refuse to open it."
fi
