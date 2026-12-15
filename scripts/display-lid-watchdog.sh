#!/usr/bin/env bash
# ---------------------------------------------------------------------------
#  display-lid-watchdog.sh
#  Daemon auxiliar del display-menu.  No se ejecuta a mano: lo lanza
#  `display.sh apply external` (modo "solo externo").
#
#  Qué hace, cada ~1.5s:
#    - Mantiene el LAYOUT DESEADO escrito por display.sh en
#      $DESIRED_FILE (ver display.sh apply()).  Si algo se desvía
#      (p.ej. ambxst re-enciende la eDP al recargar su shell, o un glitch
#      de la tapa), lo rectifica de forma idempotente.
#    - Recarga ambxst SOLO cuando el layout deseado cambia (nunca por deriva,
#      para no entrar en un bucle ambxst->enciende-eDP->recarga).
#    - Eventos de plug/tapa sobreescriben el deseado: HDMI desconectado ->
#      laptop; tapa cerrada -> solo externo. ABRIR la tapa NO cambia el layout:
#      en "solo externo" se respeta aunque abras la tapa (decisión usuario).
#    - El inhibidor de logind vive SOLO en "solo externo" (asi cerrar la tapa
#      nunca suspende en ese modo; en los demas modos no se inhibe).
# ---------------------------------------------------------------------------
# Sin -e: un test (p.ej. `[ ... ] && mon_eval`) no debe derribar al daemon.
set -uo pipefail

INT="${DISPLAY_MENU_INT:-eDP-1}"
EXT="${DISPLAY_MENU_EXT:-HDMI-A-1}"
LID="${DISPLAY_MENU_LID:-/proc/acpi/button/lid/LID0}"
LOG="${XDG_RUNTIME_DIR:-/tmp}/display-menu-watchdog.log"
LID_PID_FILE="${XDG_RUNTIME_DIR:-/tmp}/display-menu-lid-inhibit.pid"
PID_FILE="${XDG_RUNTIME_DIR:-/tmp}/display-menu-watchdog.pid"
DESIRED_FILE="${XDG_RUNTIME_DIR:-/tmp}/display-desired-layout"
FS_FILE="${XDG_RUNTIME_DIR:-/tmp}/display-menu-fullscreen"
POLL="${DISPLAY_MENU_WATCH_POLL:-1.5}"
EXT_SCALE="${DISPLAY_MENU_EXT_SCALE:-1}"
INT_SCALE="${DISPLAY_MENU_INT_SCALE:-1}"
DRY="${DISPLAY_MENU_DRYRUN:-0}"

log() { printf '%s watchdog: %s\n' "$(date '+%F %T')" "$*" >>"$LOG"; }

# hyprctl puede colgarse transitoriamente; nunca bloquear el poll.
hy() { timeout 5 hyprctl "$@" 2>/dev/null || true; }

dpms_on() { hy eval 'hl.dsp.dpms("on")' >/dev/null 2>&1 || true; }

# Spec COMPLETA en hl.monitor: Hyprland 0.56 IGNORA las parciales (output+
# disabled no hace nada); el disable necesita mode/position/scale/mirror.
spec() { printf 'hl.monitor( { output = "%s", mode = "%s", position = "%s", scale = %s, disabled = %s, mirror = "%s" } )' "$1" "$2" "$3" "$4" "$5" "${6:-}"; }
mon_eval() { hy eval "$(spec "$@")" >/dev/null 2>&1 || true; }

# Ciclo off->on del externo: re-negocia el connector para que Hyprland vuelva
# a anunciar el wl_output ante los clientes (ver display.sh ext_cycle).
ext_cycle() {
  mon_eval "$EXT" "$1" "$2" "$3" true
  sleep 0.6
  mon_eval "$EXT" "$1" "$2" "$3" false
}

int_active() {
  hy -j monitors all 2>/dev/null | jq -r --arg n "$INT" 'any(.name == $n and .disabled != true)' || echo false
}
ext_active() {
  hy -j monitors all 2>/dev/null | jq -r --arg n "$EXT" 'any(.name == $n and .disabled != true)' || echo false
}
# TV activa y a 0x0 (estado "solo externo" previo): hay que sacarla antes de
# encender la eDP en 0x0 o un instante de ambas en la misma región dispara el
# aviso nativo de Hyprland por solape de monitores.
ext_at_zero() {
  hy -j monitors all 2>/dev/null | jq -r --arg n "$EXT" 'any(.name == $n and .disabled != true and .x == 0 and .y == 0)' || echo false
}

reload_ambxst() {
  # OJO: NO durante "solo externo" (recargar ambxst re-aplica el layout
  # extend y re-energiza la eDP -> solape + aviso de Hyprland). Solo lo usa
  # recover() (display.sh) ante un cambio manual de layout.
  command -v ambxst >/dev/null 2>&1 || return 0
  setsid nohup bash "$(dirname "${BASH_SOURCE[0]}")/display.sh" ambxst-settle "$INT" "$EXT" >/dev/null 2>&1 &
  disown 2>/dev/null || true
}

inhibit_stop() {
  [ -f "$LID_PID_FILE" ] || return 0
  local pid
  pid=$(cat "$LID_PID_FILE" 2>/dev/null || true)
  [ -n "${pid:-}" ] && kill "$pid" 2>/dev/null || true
  rm -f "$LID_PID_FILE"
}

inhibit_running() {
  local pid
  pid=$(cat "$LID_PID_FILE" 2>/dev/null || true)
  [ -n "${pid:-}" ] && kill -0 "$pid" 2>/dev/null
}

inhibit_start() {
  inhibit_running && return 0
  inhibit_stop
  nohup systemd-inhibit --what=idle:sleep:handle-lid-switch --mode=block \
    --who="display-menu" \
    --why="Modo solo externo activo: no suspender al cerrar la tapa" \
    sleep infinity >/dev/null 2>&1 &
  disown 2>/dev/null || true
  echo $! >"$LID_PID_FILE"
}

ensure_inhibit() {
  if ! inhibit_running; then
    log "inhibidor ausente: recreando"
    inhibit_start
  fi
}

idle_set() {
  # IdleInhibitor global del compositor: "on" en modo solo externo para que
  # ambxst no apague el TV ni suspenda por sus listeners de idle.
  local idl="${1:-off}"
  timeout 5 qs -c display-menu ipc call display setExternalInhibit "$idl" >/dev/null 2>&1 || true
}

qs_refresh() {
  # El menú (xdg-popup anclado a la superficie de un monitor) se rompe ante
  # cualquier cambio de topología en una instancia longeva. Reinicio la
  # instancia de display-menu desacoplado tras el cambio de layout (CAPA 6).
  local idl="${1:-off}"
  setsid nohup bash "$(dirname "${BASH_SOURCE[0]}")/qs-refresh.sh" "$idl" >/dev/null 2>&1 &
  disown 2>/dev/null || true
}

# Aplica el layout por COMPLETO (ciclo + recarga + refresh). Solo cuando el
# layout DESEADO cambia; la deriva se corrige aparte en drift_fix().
apply_layout() {
  local layout="$1"
  local idl="off"; [ "$layout" = external ] && idl="on"

  hy -j clients 2>/dev/null \
    | jq -r '.[]|select(.mapped == true and .fullscreen != 0)|.address' >"$FS_FILE" 2>/dev/null || true

  case "$layout" in
    laptop)
      # TV OFF primero, luego eDP: si venimos de "Solo externo" no hay un
      # instante con ambas en pantalla ni un estado transitorio "extender".
      mon_eval "$EXT" preferred "$(right_pos)" 1 true
      mon_eval "$INT" preferred 0x0 "$INT_SCALE" false
      # Si la tapa sigue cerrada (p.ej. se desconectó el HDMI en modo solo
      # externo), NO soltar el inhibidor: logind suspendería y no habría
      # pantalla para recuperar. Se suelta cuando la tapa se abra.
      [ "$(lid_state)" != closed ] && inhibit_stop
      ;;
    external)
      mon_eval "$INT" preferred 3840x0 "$INT_SCALE" true
      ext_cycle preferred 0x0 "$EXT_SCALE"
      inhibit_start
      ;;
    extend)
      [ "$(ext_at_zero)" = true ] && mon_eval "$EXT" preferred "$(right_pos)" "$EXT_SCALE" false
      mon_eval "$INT" preferred 0x0 "$INT_SCALE" false
      ext_cycle preferred "$(right_pos)" "$EXT_SCALE"
      inhibit_stop
      ;;
    *) return 0 ;;
  esac

  dpms_on
  idle_set "$idl"
  qs_refresh "$idl"
  setsid nohup bash "$(dirname "${BASH_SOURCE[0]}")/display.sh" restore-fs 3 >/dev/null 2>&1 &
  disown 2>/dev/null || true
  log "aplicado layout=$layout (cambio)"
}

# Corrige desviaciones del layout deseado SIN tocar monitores que ya están
# bien y SIN recargar nada (evita el bucle ambxst-reload -> eDP on).
drift_fix() {
  local layout="$1"
  case "$layout" in
    laptop)
      if [ "$(ext_active)" = true ]; then
        mon_eval "$EXT" preferred "$(right_pos)" 1 true
      fi
      if [ "$(int_active)" = false ]; then
        mon_eval "$INT" preferred 0x0 "$INT_SCALE" false
      fi
      ;;
    extend)
      if [ "$(int_active)" = false ]; then
        [ "$(ext_at_zero)" = true ] && mon_eval "$EXT" preferred "$(right_pos)" "$EXT_SCALE" false
        mon_eval "$INT" preferred 0x0 "$INT_SCALE" false
      fi
      [ "$(ext_active)" = true ] || ext_cycle preferred "$(right_pos)" "$EXT_SCALE"
      ;;
    external)
      # Si la eDP se encendio por cualquier deriva (p.ej. un reload de ambxst
      # accidental), apagarla con posicion 3840x0: fuera del area de la TV,
      # sin solape ni aviso de Hyprland.
      local fixed=0
      [ "$(int_active)" = false ] || { log "deriva: $INT encendido, corrigiendo"; mon_eval "$INT" preferred 3840x0 "$INT_SCALE" true; fixed=1; }
      if [ "$(ext_active)" != true ]; then
        ext_fail=$((ext_fail + 1))
        if [ "$ext_fail" -ge 3 ]; then
          log "deriva: $EXT no responde 3 veces; fallback a $INT"
          desired_layout laptop
          apply_layout laptop
          prev_desired=laptop
          return 0
        fi
        log "deriva: $EXT apagado, ciclo de re-registro ($ext_fail/3)"
        ext_cycle preferred 0x0 "$EXT_SCALE"
        fixed=1
      else
        ext_fail=0
        local ex ey sc
        ex=$(hy -j monitors all 2>/dev/null | jq -r --arg n "$EXT" '[.[]|select(.name == $n)][0].x // 0' || echo 0)
        ey=$(hy -j monitors all 2>/dev/null | jq -r --arg n "$EXT" '[.[]|select(.name == $n)][0].y // 0' || echo 0)
        sc=$(hy -j monitors all 2>/dev/null | jq -r --arg n "$EXT" '[.[]|select(.name == $n)][0].scale // 1' || echo 1)
        if [ "$ex" != 0 ] || [ "$ey" != 0 ]; then
          log "deriva: $EXT en $ex,$ey, devolviendo a 0x0"
          ext_cycle preferred 0x0 "$EXT_SCALE"
          fixed=1
        elif ! awk -v a="$sc" -v b="$EXT_SCALE" 'BEGIN { d=a-b; if (d<0) d=-d; exit !(d <= 0.04) }'; then
          log "deriva: $EXT scale=$sc, restaurando $EXT_SCALE"
          mon_eval "$EXT" preferred 0x0 "$EXT_SCALE" false
          fixed=1
        fi
      fi
      # El popup del menú se ancla a la superficie del monitor que tenía al
      # arrancar; tras apagar la eDP hay que reiniciarlo o F8 abre en un
      # monitor deshabilitado (menú "open" pero invisible).
      [ "$fixed" = 1 ] && qs_refresh on
      ;;
  esac
}

mon_present() {
  hy -j monitors all 2>/dev/null | jq -r --arg n "$1" 'any(.name == $n)' || echo false
}

# Posición explícita del externo a la derecha de la interna. "auto-right"
# puede ser ignorado por el parser nuevo de Hyprland 0.56 y dejar ambas
# pantallas en 0x0 (solape -> ventanas recortadas).
right_pos() {
  local w
  w=$(hy -j monitors all 2>/dev/null | jq -r --arg n "$INT" '[.[]|select(.name == $n)|.width][0] // 1920' || true)
  printf '%sx0\n' "${w:-1920}"
}

lid_state() {
  awk '/^state/{print $2; exit}' "$LID/state" 2>/dev/null || echo open
}

# NO matar el inhibidor al salir: display.sh lo gestiona y, si este daemon
# muere por un fallo, el inhibidor debe seguir protegiendo la tapa.
trap 'rm -f "$PID_FILE"; exit 0' TERM INT HUP EXIT
echo $$ >"$PID_FILE"
log "watchdog iniciado (INT=$INT EXT=$EXT poll=${POLL}s dryrun=$DRY)"

[ -e "$LID/state" ] || log "aviso: $LID/state no existe; se asume 'open'"
[ "$(command -v jq)" ] || log "aviso: jq no está instalado"

prev_lid=""
# Al arrancar no re-aplicamos lo que ya está puesto: apply external reinicia
# este daemon DESPUÉS de fijar los monitores, así que arrancar con
# prev_desired vacío provocaba un segundo apply completo (ciclo off->on +
# reload de ambxst) ~1.5s después de CADA cambio de modo. Sembramos el valor
# actual para que solo actúe ante un cambio REAL de desired o un evento.
prev_desired="$(cat "$DESIRED_FILE" 2>/dev/null || true)"
[ -n "$prev_desired" ] || prev_desired=laptop
protect=0
ext_fail=0
while :; do
  lid="$(lid_state)"
  ext_on="$(ext_active)"
  ext_p="$(mon_present "$EXT")"
  was_external="$prev_desired"

  # Eventos de plug/tapa -> sobreescriben el deseado. ABRIR la tapa NO cambia
  # el layout: en "solo externo" se respeta aunque abras la tapa. El evento de
  # desconexión usa PRESENCIA del output (no disabled): al arrancar el watchdog
  # justo tras ext_cycle, ext_active puede ser false un instante y no debe
  # interpretarse como HDMI desenchufado. La deriva de disabled la corrige
  # drift_fix() con ext_active.
  event=""
  if [ "$ext_p" = false ]; then
    event=laptop
  elif [ "$lid" = closed ]; then
    event=external
  fi

  desired="$(cat "$DESIRED_FILE" 2>/dev/null || true)"
  desired="${desired:-laptop}"
  [ -n "$event" ] && { desired="$event"; printf '%s\n' "$desired" >"$DESIRED_FILE"; }

  # Venimos de solo externo, se fue el HDMI y la tapa sigue cerrada: no hay
  # pantalla visible. Mantener el inhibidor hasta que se abra la tapa evita
  # una suspensión de la que luego no se recupera la eDP.
  if [ "$was_external" = external ] && [ "$desired" = laptop ] &&
     [ "$ext_p" = false ] && [ "$lid" = closed ]; then
    protect=1
    log "HDMI ausente con tapa cerrada: se mantiene el inhibidor"
  fi
  [ "$lid" = open ] && protect=0

  if [ "$desired" != "$prev_desired" ]; then
    if [ "$DRY" = 1 ]; then
      log "DRYRUN next=$desired (lid=$lid ext_on=$ext_on)"
    else
      apply_layout "$desired"
    fi
    prev_desired="$desired"
  else
    [ "$DRY" = 1 ] || drift_fix "$desired"
  fi

  # Si el inhibidor murió (p.ej. al reiniciar sesión o por un kill externo),
  # recrearlo mientras siga el modo solo externo o mientras haya que esperar
  # a que se abra la tapa. Sin esto, cerrar la tapa puede suspender aunque el
  # layout siga siendo external.
  if [ "$DRY" != 1 ]; then
    if [ "$desired" = external ] || [ "$protect" = 1 ]; then
      ensure_inhibit
    elif [ "$lid" = open ]; then
      inhibit_stop
    fi
  fi

  prev_lid="$lid"
  sleep "$POLL"
done