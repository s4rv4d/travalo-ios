#!/bin/sh
# Regenerates the bundled toilets-and-bins snapshot (App/Travalo/Maps/Resources/amenities.json)
# from public Overpass, one region at a time (server/src/amenities.ts has the query; the regions
# are in server/src/spots.ts). Takes several minutes when the servers are busy.
# `--only tokyo,kyoto` refreshes some regions and keeps the rest from the current file.
# OVERPASS_CONTACT (optional) goes in the User-Agent.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/App/Travalo/Maps/Resources/amenities.json"
mkdir -p "$(dirname "$OUT")"
cd "$ROOT/server"
[ -d node_modules ] || npm ci
npx tsx scripts/amenities-snapshot.ts "$OUT" "$@"
ls -l "$OUT"
