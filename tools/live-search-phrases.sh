#!/usr/bin/env bash
# Asks TMDb the phrases in Tests/FeatureSearchCoreTests/LiveSearchPhraseTests.swift. Run by hand: at most
# 270 requests, one at a time and under three a second, stopping at the first refusal.
#
# Uses TMDB_BEARER_TOKEN from the environment, or from ~/.config/plozz/Secrets.local.xcconfig.
set -euo pipefail
cd "$(dirname "$0")/.."
token="${TMDB_BEARER_TOKEN:-}"
secrets="$HOME/.config/plozz/Secrets.local.xcconfig"
if [[ -z "$token" && -f "$secrets" ]]; then
  token="$(sed -nE 's/^[[:space:]]*TMDB_BEARER_TOKEN[[:space:]]*=[[:space:]]*([^[:space:]]+).*/\1/p' "$secrets" | tail -1)"
fi
if [[ -z "$token" ]]; then
  echo "live-search-phrases.sh: set TMDB_BEARER_TOKEN first." >&2
  exit 2
fi
# xcodebuild passes this to the tests without the prefix.
export TEST_RUNNER_PLOZZ_LIVE_SEARCH_TMDB_TOKEN="$token"
exec tools/run-tests.sh FeatureSearchCoreTests
