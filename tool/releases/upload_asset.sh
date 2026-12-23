#!/usr/bin/env bash
set -eu

if [ "$#" -lt 2 ]; then
    echo "Usage: $0 TAG FILE [FILE ...]" >&2
    exit 2
fi

caldo_release_repo=EgorPanteleev/Caldo
gh release upload --repo "$caldo_release_repo" "$@"

# Updating a published release's files does not fire a GitHub release event.
if ! gh workflow run announce-release.yml --repo "$caldo_release_repo" --ref master; then
    echo "The files were uploaded. Rerun Announce release from master to publish the catalog." >&2
    exit 1
fi
