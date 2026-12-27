#!/usr/bin/env bash
# SwiftPM cannot patch a remote dependency. Prepare a local, pinned source tree
# before resolving either PadRDPCore or the Xcode project. Never edit a SwiftPM cache.
set -euo pipefail
cd "$(dirname "$0")/.."
revision=bd2091c9c7229c1a6995be5026b5600c4e0140aa
patch="$PWD/Scripts/rdpkit-audio-input.patch"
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
if git diff --quiet HEAD && git apply --check "$patch"; then
    git apply "$patch"
fi
# Also check repeat runs, without overwriting local changes.
git apply --check --reverse "$patch"
