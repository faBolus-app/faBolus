#!/usr/bin/env bash
# Copies the link to the Pebble from a faBolusPebble commit into Packages/PebbleLink, and records it in its PIN.
# The watch's firmware compiles the same C file, so change it, and test it, there.
#   scripts/sync-pebble-link.sh <faBolusPebble commit> [faBolusPebble checkout]
set -euo pipefail
cd "$(dirname "$0")/.."
pebble="${2:-../faBolusPebble}"
package="Packages/PebbleLink"
paths=(Sources/CFabolusLink Sources/PebbleLink)
commit="$(git -C "$pebble" rev-parse --verify "$1^{commit}")"
for path in "${paths[@]}"; do rm -rf "${package:?}/$path"; done
git -C "$pebble" archive "$commit:link" "${paths[@]}" | tar -x -C "$package"
echo "$commit" >"$package/PIN"
echo "$package holds faBolusPebble's link at $commit"
