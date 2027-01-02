#!/usr/bin/env bash
# Runs the live ATV-data search verification suite in
# Tests/AppRuntimeTests/LiveATVDataSearchTests.swift against the household's
# read-only Jellyfin, Seerr, and TMDb credentials.
#
# Never prints credential values. Reads strictly from the environment or:
#   ~/.config/plozz/Secrets.local.xcconfig  (TMDB_BEARER_TOKEN)
#   ~/.config/plozz/jellyfin-shots.env      (PLOZZ_SHOTS_JELLYFIN_*)
#   ~/.config/plozz/seerr-shots.env         (PLOZZ_SHOTS_SEERR_*)
#
# Optional AI endpoint verification (testArray5):
#   PLOZZ_LIVE_AI_URL, PLOZZ_LIVE_AI_KEY, PLOZZ_LIVE_AI_MODEL
#
# Usage:
#   tools/live-atv-search-tests.sh
#   tools/live-atv-search-tests.sh testArray1_LiveSiriAndExactOwnedQueries
#   tools/live-atv-search-tests.sh LiveATVDataSearchTests/testArray2_LiveFilteredSearchWatchedDisjunctionAndWriters
set -euo pipefail

cd "$(dirname "$0")/.."

read_env_value() {
  local file="$1"
  local key="$2"
  [[ -f "$file" ]] || return 0
  local line
  line="$(grep -E "^[[:space:]]*(export[[:space:]]+)?${key}[[:space:]]*=" "$file" | tail -1 || true)"
  [[ -n "$line" ]] || return 0
  local value="${line#*=}"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  if [[ "$value" == \"*\" && "$value" == *\" && ${#value} -ge 2 ]]; then
    value="${value:1:${#value}-2}"
  elif [[ "$value" == \'*\' && "$value" == *\' && ${#value} -ge 2 ]]; then
    value="${value:1:${#value}-2}"
  fi
  printf '%s' "$value"
}

jf_env_file="$HOME/.config/plozz/jellyfin-shots.env"
seerr_env_file="$HOME/.config/plozz/seerr-shots.env"

tmdb_token="${PLOZZ_LIVE_TMDB_TOKEN:-${TMDB_BEARER_TOKEN:-}}"
secrets_file="$HOME/.config/plozz/Secrets.local.xcconfig"
if [[ -z "$tmdb_token" && -f "$secrets_file" ]]; then
  tmdb_token="$(sed -nE 's/^[[:space:]]*TMDB_BEARER_TOKEN[[:space:]]*=[[:space:]]*([^[:space:]]+).*/\1/p' "$secrets_file" | tail -1)"
fi

jellyfin_url="${PLOZZ_LIVE_JELLYFIN_URL:-$(read_env_value "$jf_env_file" "PLOZZ_SHOTS_JELLYFIN_URL")}"
jellyfin_user="${PLOZZ_LIVE_JELLYFIN_USER:-$(read_env_value "$jf_env_file" "PLOZZ_SHOTS_JELLYFIN_USER")}"
jellyfin_password="${PLOZZ_LIVE_JELLYFIN_PASSWORD:-$(read_env_value "$jf_env_file" "PLOZZ_SHOTS_JELLYFIN_PASSWORD")}"
seerr_url="${PLOZZ_LIVE_SEERR_URL:-$(read_env_value "$seerr_env_file" "PLOZZ_SHOTS_SEERR_URL")}"
seerr_key="${PLOZZ_LIVE_SEERR_KEY:-$(read_env_value "$seerr_env_file" "PLOZZ_SHOTS_SEERR_KEY")}"

missing=()
[[ -n "$tmdb_token" ]] || missing+=("TMDB_BEARER_TOKEN")
[[ -n "$jellyfin_url" ]] || missing+=("PLOZZ_SHOTS_JELLYFIN_URL")
[[ -n "$jellyfin_user" ]] || missing+=("PLOZZ_SHOTS_JELLYFIN_USER")
[[ -n "$jellyfin_password" ]] || missing+=("PLOZZ_SHOTS_JELLYFIN_PASSWORD")
if [[ ${#missing[@]} -gt 0 ]]; then
  echo "live-atv-search-tests.sh: missing required setting(s): ${missing[*]}" >&2
  exit 2
fi

# xcodebuild strips the TEST_RUNNER_ prefix when launching the test process.
export TEST_RUNNER_PLOZZ_LIVE_ATV_SEARCH=1
export TEST_RUNNER_PLOZZ_LIVE_TMDB_TOKEN="$tmdb_token"
export TEST_RUNNER_PLOZZ_LIVE_JELLYFIN_URL="$jellyfin_url"
export TEST_RUNNER_PLOZZ_LIVE_JELLYFIN_USER="$jellyfin_user"
export TEST_RUNNER_PLOZZ_LIVE_JELLYFIN_PASSWORD="$jellyfin_password"

if [[ -n "$seerr_url" && -n "$seerr_key" ]]; then
  export TEST_RUNNER_PLOZZ_LIVE_SEERR_URL="$seerr_url"
  export TEST_RUNNER_PLOZZ_LIVE_SEERR_KEY="$seerr_key"
fi

if [[ -n "${PLOZZ_LIVE_AI_URL:-}" ]]; then
  export TEST_RUNNER_PLOZZ_LIVE_AI_URL="$PLOZZ_LIVE_AI_URL"
fi
if [[ -n "${PLOZZ_LIVE_AI_KEY:-}" ]]; then
  export TEST_RUNNER_PLOZZ_LIVE_AI_KEY="$PLOZZ_LIVE_AI_KEY"
fi
if [[ -n "${PLOZZ_LIVE_AI_MODEL:-}" ]]; then
  export TEST_RUNNER_PLOZZ_LIVE_AI_MODEL="$PLOZZ_LIVE_AI_MODEL"
fi

target="AppRuntimeTests"
if [[ $# -gt 0 && -n "$1" ]]; then
  case "$1" in
    AppRuntimeTests|AppRuntimeTests/*) target="$1" ;;
    LiveATVDataSearchTests/*) target="AppRuntimeTests/$1" ;;
    *) target="AppRuntimeTests/LiveATVDataSearchTests/$1" ;;
  esac
fi

exec tools/run-tests.sh "$target"
