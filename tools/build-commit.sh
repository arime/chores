#!/bin/bash
#
# Print the commit a build was made from.
#
#   tools/build-commit.sh 1.4.0-2
#   tools/build-commit.sh 1.4.0 2
#
# That is the commit that set this version and build. Tag a release on it:
#
#   git tag -a v1.4.0 "$(tools/build-commit.sh 1.4.0-2)" -m 'App Store 1.4.0 — build 2'

set -euo pipefail

readonly REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly PBXPROJ='App/Chores.xcodeproj/project.pbxproj'

fail() { printf '\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }

case "$#" in
	1) [ "$1" != '-h' ] && [ "$1" != '--help' ] || { sed -n '2,10p' "${BASH_SOURCE[0]}"; exit 0; }
	   version="${1%-*}" build="${1##*-}"
	   [ "$version" != "$1" ] || fail "'$1' is not a build like 1.4.0-2" ;;
	2) version="$1" build="$2" ;;
	*) fail 'usage: tools/build-commit.sh <version>-<build>' ;;
esac

cd "$REPO_ROOT"

# Only commits that changed a version line can have set this pair, and the newest
# of them that has it is the one that did: anything newer changed it again.
for commit in $(git log --format=%h -G '(CURRENT_PROJECT_VERSION|MARKETING_VERSION) = ' -- "$PBXPROJ"); do
	file="$(git show "$commit:$PBXPROJ")"
	if grep -q -F "MARKETING_VERSION = $version;" <<<"$file" &&
		grep -q -F "CURRENT_PROJECT_VERSION = $build;" <<<"$file"; then
		echo "$commit"
		exit 0
	fi
done

fail "no commit sets version $version build $build"
