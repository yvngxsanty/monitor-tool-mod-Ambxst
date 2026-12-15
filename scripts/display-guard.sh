#!/usr/bin/env bash
set -u

RUNTIME="${XDG_RUNTIME_DIR:-/tmp}"
DESIRED="$RUNTIME/display-desired-layout"
LOCK="$RUNTIME/display-guard.lock"

command -v flock >/dev/null 2>&1 && { exec 9>"$LOCK"; flock -n 9 || exit 0; }
command -v jq >/dev/null 2>&1 || exit 0
command -v hyprctl >/dev/null 2>&1 || exit 0

is_builtin() { case "$1" in eDP*|LVDS*|panel*|IDP*) return 0;; *) return 1;; esac; }

enable_internal() {
  local int="$1" scale="$2"
  [ -n "$int" ] || return 0
  timeout 5 hyprctl eval "hl.monitor( { output = \"$int\", mode = \"preferred\", position = \"0x0\", scale = $scale, disabled = false, mirror = \"\" } )" >/dev/null 2>&1 || true
  printf 'laptop\n' >"$DESIRED"
}

while :; do
  data="$(timeout 3 hyprctl -j monitors all 2>/dev/null || true)"
  if [ -z "$data" ] || ! jq -e 'type == "array"' >/dev/null 2>&1 <<<"$data"; then
    sleep 2
    continue
  fi

  int_json="$(jq -c '[.[] | select((.name // "") | test("^(eDP|LVDS|panel|IDP)"))][0] // empty' <<<"$data")"
  ext_json="$(jq -c '[.[] | select(((.name // "") | test("^(eDP|LVDS|panel|IDP)")) | not)][0] // empty' <<<"$data")"
  int_name="$(jq -r '.name // empty' <<<"${int_json:-null}" 2>/dev/null)"
  int_scale="$(cat "$RUNTIME/display-menu-int-scale" 2>/dev/null || true)"
  [ -n "$int_scale" ] || int_scale="$(jq -r '.scale // 1' <<<"${int_json:-null}" 2>/dev/null)"
  int_on="$(jq -r '((.disabled // false) | not)' <<<"${int_json:-null}" 2>/dev/null)"
  ext_on="$(jq -r '((.disabled // false) | not)' <<<"${ext_json:-null}" 2>/dev/null)"
  active="$(jq -r '[.[] | select((.disabled // false) | not)] | length' <<<"$data")"
  desired="$(cat "$DESIRED" 2>/dev/null || true)"

  if [ "$active" = 0 ]; then
    enable_internal "$int_name" "$int_scale"
  elif [ "$desired" = external ] && [ "$ext_on" != true ] && [ "$int_on" != true ]; then
    enable_internal "$int_name" "$int_scale"
  fi

  sleep 2
done
