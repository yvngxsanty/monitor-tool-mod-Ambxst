#!/usr/bin/env bash
# Uso: qs-refresh.sh <on|off>
#
# Reinicia la instancia de display-menu tras un cambio de layout (fix CAPA 6).
# Una instancia longeva guarda pantallas obsoletas tras una cambio de
# topología y el xdg-popup del menú deja de mapear (F8 no muestra nada).
# Se lanza desacoplado y con retardo: applyProc corre como hijo de la propia
# instancia de quickshell, así que matarla desde el padre dejaría el apply
# a medias.
set -u

idl="${1:-off}"

# Si Hyprland ya terminó (logout/crash), no relanzar Quickshell sin Wayland:
# QGuiApplication aborta y deja un core dump (observado 2026-11-25).
[ -n "${WAYLAND_DISPLAY:-}" ] && [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] || exit 0

sleep 1.2
[ -n "${WAYLAND_DISPLAY:-}" ] && [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] || exit 0

# Matchea el token de config sin importar flags (qs -d -c display-menu y
# qs -n -d -c display-menu). El comm=="qs" evita matar a cualquier proceso
# que mencione el patrón por accidente (p.ej. shells).
for pid in $(pgrep -f -- '-c display-menu'); do
  comm=$(ps -o comm= -p "$pid" 2>/dev/null || true)
  [ "$comm" = "qs" ] && kill "$pid" 2>/dev/null || true
done

sleep 0.3

qs -n -d -c display-menu >/dev/null 2>&1 &
disown 2>/dev/null || true

sleep 1.2
qs -c display-menu ipc call display setExternalInhibit "$idl" >/dev/null 2>&1 || true