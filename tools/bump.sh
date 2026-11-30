#!/bin/bash
#
# Bump the build number, and optionally the version, ready for a TestFlight
# upload.
#
#   tools/bump.sh          # next build of the same version: 1.4.0-2 → 1.4.0-3
#   tools/bump.sh patch    # 1.4.0 → 1.4.1, build 1
#   tools/bump.sh minor    # 1.4.0 → 1.5.0, build 1
#   tools/bump.sh major    # 1.4.0 → 2.0.0, build 1
#   tools/bump.sh 1.6.0    # an explicit version, build 1
#
# A bump means a build: commit the project file, then run tools/testflight.sh.
# The bump commit is that build's source; tools/build-commit.sh finds it.

set -euo pipefail

readonly REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly PBXPROJ="$REPO_ROOT/App/Chores.xcodeproj/project.pbxproj"

fail() { printf '\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }
setting() { grep -m1 -E "$1 = " "$PBXPROJ" | sed -E 's/.*= (.*);/\1/'; }

current_version="$(setting MARKETING_VERSION)"
current_build="$(setting CURRENT_PROJECT_VERSION)"

# 1.3 shipped before versions were semantic; read a missing part as 0.
IFS=. read -r major minor patch <<<"$current_version"
major="${major:-0}" minor="${minor:-0}" patch="${patch:-0}"

case "${1:-}" in
	-h|--help) sed -n '2,13p' "${BASH_SOURCE[0]}"; exit 0 ;;
	'')
		[[ "$current_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
			fail "$current_version is not a MAJOR.MINOR.PATCH version. Start the next one with patch, minor, major or an explicit version."
		[[ "$current_build" =~ ^[0-9]+$ ]] ||
			fail "build $current_build is not a counter. Start the next version with patch, minor, major or an explicit version."
		version="$current_version"
		build=$((current_build + 1))
		;;
	patch) version="$major.$minor.$((patch + 1))"; build=1 ;;
	minor) version="$major.$((minor + 1)).0"; build=1 ;;
	major) version="$((major + 1)).0.0"; build=1 ;;
	*)
		[[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "'$1' is not a version like 1.4.0"
		[ "$1" != "$current_version" ] || fail "the version is already $1. Run tools/bump.sh with no argument for its next build."
		version="$1"
		build=1
		;;
esac

sed -i '' -E "s/CURRENT_PROJECT_VERSION = [^;]+;/CURRENT_PROJECT_VERSION = $build;/" "$PBXPROJ"
sed -i '' -E "s/MARKETING_VERSION = [^;]+;/MARKETING_VERSION = $version;/" "$PBXPROJ"

echo "$current_version-$current_build → $version-$build"
echo "Commit App/Chores.xcodeproj/project.pbxproj, then run tools/testflight.sh."
