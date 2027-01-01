#!/usr/bin/env bash
# SwiftPM cannot patch a remote dependency. Prepare a local, pinned source tree
# before resolving either PadRDPCore or the Xcode project. Never edit a SwiftPM cache.
set -euo pipefail
cd "$(dirname "$0")/.."
revision=bd2091c9c7229c1a6995be5026b5600c4e0140aa
patches=("$PWD"/Scripts/rdpkit-*.patch)
dest=Packages/PadRDPCore/Vendor/RDPKit

if [[ ! -e "$dest" ]]; then
    git -c core.autocrlf=false clone --quiet --branch 0.11.0 --depth 1 \
        https://github.com/steelbrain/RDPKit.git "$dest"
fi
cd "$dest"
if [[ "$(git rev-parse HEAD)" != "$revision" ]]; then
    echo 'Unexpected RDPKit checkout. Check Vendor/RDPKit before building.' >&2
    exit 1
fi
# A previous run may already have applied some of the independent patches.
# Refuse conflicts before applying any pending changes. Never reset local edits.
pending=()
for patch in "${patches[@]}"; do
    if ! git apply --check --reverse "$patch" 2>/dev/null; then
        git apply --check "$patch"
        pending+=("$patch")
    fi
done
if (( ${#pending[@]} )); then
    git apply "${pending[@]}"
fi
git apply --check --reverse "${patches[@]}"
