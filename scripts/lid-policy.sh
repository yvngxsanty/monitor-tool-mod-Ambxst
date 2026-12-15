#!/usr/bin/env bash
set -u

action="${1:-}"
runtime="${XDG_RUNTIME_DIR:-/tmp}"
layout="$(cat "$runtime/display-desired-layout" 2>/dev/null || true)"

# En Solo externo la tapa no debe bloquear ni apagar la pantalla externa.
# El watchdog/inhibidor se encarga de mantener la sesión y la eDP apagada.
[ "$layout" = external ] && exit 0

case "$action" in
  close)
    loginctl lock-session >/dev/null 2>&1 || true
    axctl monitor set-dpms 0 0 >/dev/null 2>&1 || true
    ;;
  open)
    axctl monitor set-dpms 0 1 >/dev/null 2>&1 || true
    ;;
esac
