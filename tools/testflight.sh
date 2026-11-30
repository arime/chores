#!/bin/bash
#
# Archive Chores and upload it to TestFlight, as Xcode's Distribute App does.
#
#   tools/testflight.sh                  # archive and upload
#   tools/testflight.sh --archive-only   # stop before uploading
#   tools/testflight.sh --skip-db-check  # skip the hosted migration gate
#
# Uploads the version and build committed by tools/bump.sh, and refuses unless
# the app's source is exactly that bump commit's.
#
# Internal testers get the build once processed. External testers need it added
# to their group and through Beta App Review:
#
#   tools/testflight.sh --external                    # upload, wait, then do both
#   tools/testflight.sh --external-only --build 2     # just those two, on an
#                                                     # already-uploaded build of
#                                                     # the project's version
#   tools/testflight.sh --external --whats-new 'Finnish translation'
#   tools/testflight.sh --external --external-group 'Public link'
#
# It checks that hosted migrations are up to date but never pushes them, and
# does not run tests, bump, commit or tag.
#
# Signs with the Apple ID in Xcode by default. --external, or a headless run,
# needs an App Store Connect API key instead:
#
#   ASC_KEY_PATH=~/.appstoreconnect/private_keys/AuthKey_XXXXXXXXXX.p8
#   ASC_KEY_ID=XXXXXXXXXX
#   ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx

set -euo pipefail

readonly REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly PROJECT="App/Chores.xcodeproj"
readonly SCHEME="Chores"
readonly BUNDLE_ID="com.metsahalme.Chores"
readonly EXPORT_OPTIONS="App/ExportOptions.plist"
readonly ARCHIVE="build/Chores.xcarchive"
readonly LOG="build/testflight.log"

readonly DEFAULT_EXTERNAL_GROUP='External Testers'
# Processing usually takes a few minutes. Twenty is generous enough that hitting
# it means something is wrong rather than slow.
readonly PROCESSING_TIMEOUT=1200

build_number=""
skip_db_check=0
archive_only=0
external=0
external_only=0
external_group="${ASC_EXTERNAL_GROUP:-$DEFAULT_EXTERNAL_GROUP}"
whats_new=""

while [ $# -gt 0 ]; do
	case "$1" in
		--build) build_number="${2:-}"; shift 2 ;;
		--skip-db-check) skip_db_check=1; shift ;;
		--archive-only) archive_only=1; shift ;;
		--external) external=1; shift ;;
		--external-only) external=1; external_only=1; shift ;;
		--external-group) external_group="${2:-}"; shift 2 ;;
		--whats-new) whats_new="${2:-}"; shift 2 ;;
		-h|--help) sed -n '2,30p' "${BASH_SOURCE[0]}"; exit 0 ;;
		*) echo "unknown option: $1" >&2; exit 2 ;;
	esac
done

cd "$REPO_ROOT"

step() { printf '\n\033[1m==> %s\033[0m\n' "$1"; }
fail() { printf '\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }

readonly PBXPROJ="$PROJECT/project.pbxproj"
setting() { grep -m1 -E "$1 = " "$PBXPROJ" | sed -E 's/.*= (.*);/\1/'; }

# Build numbers count from 1 within a version, so the version is part of every
# build's name: 1.4.0-2. --external-only acts on a build of this version too.
version="$(setting MARKETING_VERSION)"

# ---------------------------------------------------------------------------
# External distribution
# ---------------------------------------------------------------------------

distribute_externally() {
	local app_id build_id group_id

	step "Distributing build $version-$build_number to '$external_group'"

	app_id="$(asc_app_id "$BUNDLE_ID")"
	# Resolved before the wait, so a mistyped group name fails now rather than
	# after twenty minutes of polling.
	group_id="$(asc_group_id "$app_id" "$external_group")"

	echo 'Waiting for App Store Connect to finish processing the build...'
	build_id="$(asc_wait_for_processing "$app_id" "$build_number" "$version" "$PROCESSING_TIMEOUT")"
	echo "Build $version-$build_number is processed."

	asc_set_whats_new "$build_id" "$whats_new"
	asc_add_to_group "$build_id" "$group_id"
	echo "Added to '$external_group'."

	asc_submit_review "$build_id"
	echo 'Submitted for Beta App Review.'

	printf '\n\033[1m==> Build %s is with Beta App Review\033[0m\n' "$version-$build_number"
	cat <<-EOF
	Testers on the public link get it once Apple approves, which is a queue: a
	day or so for the first build of a new version, usually quick after that.
	Watch TestFlight → iOS Builds, or the email.
	EOF
}

# ---------------------------------------------------------------------------
# Pre-flight
# ---------------------------------------------------------------------------

step 'Pre-flight'

# Flag combinations that cannot mean anything, caught before any work.
if [ "$external" -eq 1 ] && [ "$archive_only" -eq 1 ]; then
	fail '--archive-only stops before uploading, so there is nothing for --external to distribute.'
fi

if [ "$external" -eq 1 ]; then
	if [ "$external_only" -eq 1 ] && [ -z "$build_number" ]; then
		fail '--external-only needs --build <number>, naming a build already uploaded.'
	fi

	# shellcheck source=tools/asc-api.sh
	. "$REPO_ROOT/tools/asc-api.sh"
	asc_require_credentials
	command -v jq >/dev/null 2>&1 || fail 'external distribution needs jq on PATH.'
fi

# --external-only acts on an uploaded build and touches nothing local.
if [ "$external_only" -eq 1 ]; then
	echo "Acting on build $version-$build_number, already uploaded."
	distribute_externally
	exit 0
fi

# Every other run uploads, and the number it uploads is the committed one.
[ -z "$build_number" ] ||
	fail '--build is only for --external-only. To upload a new build, run tools/bump.sh and commit the change.'

[ -f App/Chores/Secrets.swift ] ||
	fail 'App/Chores/Secrets.swift is missing. Copy App/Chores/Secrets.swift.example and fill in the Hosted values.'

[ -f "$EXPORT_OPTIONS" ] || fail "$EXPORT_OPTIONS is missing."

# Resolved here rather than at upload time, so a mistake costs nothing instead of
# surfacing after a two-minute archive.
auth_args=()
auth_description='Authenticating as the Apple ID signed into Xcode.'
if [ -n "${ASC_KEY_PATH:-}" ] || [ -n "${ASC_KEY_ID:-}" ] || [ -n "${ASC_ISSUER_ID:-}" ]; then
	[ -n "${ASC_KEY_PATH:-}" ] && [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ] ||
		fail 'set all three of ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID, or none of them.'
	[ -f "$ASC_KEY_PATH" ] || fail "no App Store Connect API key at $ASC_KEY_PATH"
	auth_description='Authenticating with an App Store Connect API key.'
	auth_args=(
		-authenticationKeyPath "$ASC_KEY_PATH"
		-authenticationKeyID "$ASC_KEY_ID"
		-authenticationKeyIssuerID "$ASC_ISSUER_ID"
	)
fi

# A Release build talks to hosted, so an unpushed migration breaks it for testers.
if [ "$skip_db_check" -eq 0 ]; then
	if ! command -v supabase >/dev/null 2>&1; then
		fail 'the supabase CLI is not on PATH. Install it, or pass --skip-db-check.'
	fi
	echo 'Checking hosted migrations (dry run — nothing is applied)...'
	if ! supabase db push --dry-run --output-format json 2>/dev/null | grep -q '"upToDate":true'; then
		fail 'hosted Supabase has pending migrations. Run `supabase db push` first, then re-run this.'
	fi
	echo 'Hosted database is up to date.'
fi

# The bump commit is the build's only record, so the app's source must be
# exactly that commit's. Docs and tools may differ.
readonly APP_SOURCE=(App Sources Package.swift)
if [ -n "$(git status --porcelain -- "${APP_SOURCE[@]}")" ]; then
	fail 'the app has uncommitted changes. Commit them, run tools/bump.sh, commit that, and re-run.'
fi
bump_commit="$(git log -1 --format=%h -G '(CURRENT_PROJECT_VERSION|MARKETING_VERSION) = ' -- "$PBXPROJ")"
[ -n "$bump_commit" ] || fail "no commit sets the build number in $PBXPROJ."
if ! git diff --quiet "$bump_commit" HEAD -- "${APP_SOURCE[@]}"; then
	fail "the app has changed since $bump_commit set the build number. Run tools/bump.sh, commit it, and re-run."
fi

build_number="$(setting CURRENT_PROJECT_VERSION)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && [[ "$build_number" =~ ^[1-9][0-9]*$ ]] ||
	fail "$version-$build_number is not a MAJOR.MINOR.PATCH version with a build counter. Run tools/bump.sh patch (or minor, major), commit it, and re-run."

# Testers see this as What to Test. The commit subject is what actually changed,
# and the build number is what they can quote back when reporting something.
[ -n "$whats_new" ] || whats_new="$(git log -1 --pretty=%s) (build $version-$build_number)"

echo "Scheme:       $SCHEME (Release)"
echo "Version:      $version"
echo "Build number: $build_number"
echo "Commit:       $bump_commit"
if [ "$external" -eq 1 ]; then
	echo "External:     '$external_group', then Beta App Review"
fi

mkdir -p build
rm -rf "$ARCHIVE"

# ---------------------------------------------------------------------------
# Archive
# ---------------------------------------------------------------------------

step "Archiving $BUNDLE_ID $build_number"

# GENERATE_INFOPLIST_FILE is YES and App/Info.plist declares no CFBundleVersion,
# so CURRENT_PROJECT_VERSION from the project file is what reaches the bundle.
xcodebuild \
	-project "$PROJECT" \
	-scheme "$SCHEME" \
	-configuration Release \
	-destination 'generic/platform=iOS' \
	-archivePath "$ARCHIVE" \
	-allowProvisioningUpdates \
	archive 2>&1 | tee "$LOG"

# ---------------------------------------------------------------------------
# Verify the archive
#
# Without the Sign in with Apple entitlement, sign-in fails at runtime with an
# error that names nothing, and no test reaches that path.
# ---------------------------------------------------------------------------

step 'Verifying the archive'

readonly APP="$ARCHIVE/Products/Applications/Chores.app"
[ -d "$APP" ] || fail "no app bundle at $APP"

archived_version="$(plutil -extract ApplicationProperties.CFBundleVersion raw -o - "$ARCHIVE/Info.plist")"
[ "$archived_version" = "$build_number" ] ||
	fail "archive is build $archived_version, expected $build_number"

archived_id="$(plutil -extract ApplicationProperties.CFBundleIdentifier raw -o - "$ARCHIVE/Info.plist")"
[ "$archived_id" = "$BUNDLE_ID" ] ||
	fail "archive is $archived_id, expected $BUNDLE_ID"

# A simulator build would carry no signature and an empty entitlements blob, and
# would be rejected on upload. LSRequiresIPhoneOS proves this is a device build.
plutil -extract LSRequiresIPhoneOS raw -o - "$APP/Info.plist" >/dev/null 2>&1 ||
	fail 'archive is not a device build'

if ! codesign -d --entitlements - --xml "$APP" 2>/dev/null |
	plutil -p - | grep -q 'com.apple.developer.applesignin'; then
	fail 'com.apple.developer.applesignin is missing from the signed entitlements. Check CODE_SIGN_ENTITLEMENTS and that the App ID has Sign in with Apple enabled.'
fi

[ -d "$ARCHIVE/dSYMs/Chores.app.dSYM" ] ||
	fail 'no dSYM in the archive; crash reports from testers would not symbolicate'

[ -f "$APP/PrivacyInfo.xcprivacy" ] ||
	fail 'PrivacyInfo.xcprivacy is not in the bundle'

echo 'Build number, bundle id, device build, Sign in with Apple entitlement, dSYM, privacy manifest: all present.'

if [ "$archive_only" -eq 1 ]; then
	step 'Done (--archive-only)'
	echo "Archive: $ARCHIVE"
	exit 0
fi

# ---------------------------------------------------------------------------
# Export and upload
# ---------------------------------------------------------------------------

step 'Exporting and uploading to App Store Connect'

echo "$auth_description"

# exportArchive re-signs the development-signed archive for distribution and
# uploads it directly (destination=upload), so no .ipa is left behind.
xcodebuild -exportArchive \
	-archivePath "$ARCHIVE" \
	-exportOptionsPlist "$EXPORT_OPTIONS" \
	-exportPath build/export \
	-allowProvisioningUpdates \
	"${auth_args[@]+"${auth_args[@]}"}" 2>&1 | tee -a "$LOG"

step "Uploaded build $version-$build_number from $bump_commit"
cat <<EOF
Processing in App Store Connect takes a few minutes. The internal test group has
"Automatically distribute builds" enabled, so testers get it without any further
step; watch for the email, or check TestFlight → iOS Builds.

Build log: $LOG
EOF

if [ "$external" -eq 1 ]; then
	distribute_externally
fi
