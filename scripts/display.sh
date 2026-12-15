#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="display-menu"
WATCHDOG="$DIR/display-lid-watchdog.sh"
GUARD="$DIR/display-guard.sh"

LID_PID_FILE="${XDG_RUNTIME_DIR:-/tmp}/display-menu-lid-inhibit.pid"
WATCH_PID_FILE="${XDG_RUNTIME_DIR:-/tmp}/display-menu-watchdog.pid"
DESIRED_FILE="${XDG_RUNTIME_DIR:-/tmp}/display-desired-layout"
FS_FILE="${XDG_RUNTIME_DIR:-/tmp}/display-menu-fullscreen"
LOCK_FILE="${XDG_RUNTIME_DIR:-/tmp}/display-menu.lock"
INT_SCALE_FILE="${XDG_RUNTIME_DIR:-/tmp}/display-menu-int-scale"

take_lock() {
  command -v flock >/dev/null 2>&1 || return 0
  exec 9>"$LOCK_FILE" || return 0
  flock -n 9 || return 1
  return 0
}

guard_start() {
  [ -x "$GUARD" ] || return 0
  setsid nohup "$GUARD" >/dev/null 2>&1 9>&- &
  disown 2>/dev/null || true
}

usage() {
  echo "uso:"
  echo "  display.sh query"
  echo "  display.sh apply <layout> <int> <int_mode> <int_scale> <ext> <ext_mode> <ext_scale> <pos>"
  echo "  display.sh recover"
  echo "  display.sh watchdog start|stop"
  echo "  display.sh toggle"
  echo "layouts: laptop | mirror | extend | external"
  exit 1
}

# Hyprland 0.56: hl.monitor() IGNORA las especificaciones parciales. El
# disable necesita el MISMO objeto completo que el enable, con disabled=true,
# si no hace nada (verificado 2026-09-12).
mon_spec() {
  # $1=output $2=mode $3=position $4=scale $5=disabled(true|false) $6=mirror
  printf 'hl.monitor( { output = "%s", mode = "%s", position = "%s", scale = %s, disabled = %s, mirror = "%s" } )' \
    "$1" "$2" "$3" "$4" "$5" "${6:-}"
}

# hyprctl puede colgarse transitoriamente (socket); nunca bloquear el apply.
hy() { timeout 5 hyprctl "$@" 2>/dev/null || true; }

enable_mon() {
  hy eval "$(mon_spec "$1" "$2" "$3" "$4" false "")" >/dev/null
}

disable_mon() {
  hy eval "$(mon_spec "$1" "${2:-preferred}" "${3:-0x0}" "${4:-1}" true "")" >/dev/null
}

# (Re)registra el wl_output del externo. Hyprland 0.56.2 solo anuncia al
# cliente el HDMI cuando el connector se re-negocia: un ciclo off->on con la
# spec COMPLETA aplica el modeset y crea el wl_output global. Sin esto
# ambxst/grim/qs no ven la TV ("Hyprland vacío"). Verificado 2026-09-12.
ext_cycle() {
  local ext="$1" mode="$2" pos="$3" scale="$4"
  [ -n "$ext" ] || return 0
  hy eval "$(mon_spec "$ext" "$mode" "$pos" "$scale" true "")" >/dev/null 2>&1 || true
  sleep 0.6
  hy eval "$(mon_spec "$ext" "$mode" "$pos" "$scale" false "")" >/dev/null 2>&1 || true
}

mirror_mon() {
  hy eval "hl.monitor( { output = \"$1\", mode = \"$2\", position = \"0x0\", scale = $3, disabled = false, mirror = \"$4\" } )" >/dev/null
}

dpms_on() {
  # Hyprland 0.56: `dispatch dpms on` sale con código 7 (rotura de Lua).
  # La forma que funciona es evaluar hl.dsp.dpms("on").
  hy eval 'hl.dsp.dpms("on")' >/dev/null 2>&1 || true
}

idle_set() {
  # "on|off": activa/desactiva el IdleInhibitor global del compositor.
  # Con "on" la sesión jamás se marca idle -> ambxst no atenúa/bloquea/
  # apaga la pantalla ni suspende (listeners de idle 150s/300s/330s/1800s).
  local idl="${1:-off}"
  timeout 5 qs -c "$CONFIG" ipc call display setExternalInhibit "$idl" >/dev/null 2>&1 || true
}

qs_refresh() {
  # Reinicia la instancia de display-menu tras un cambio de layout (CAPA 6).
  # Recibe "on|off": estado del IdleInhibitor a restaurar tras relanzar.
  # La lógica vive en qs-refresh.sh (desacoplada y con retardo porque
  # applyProc es hijo de la propia instancia de quickshell).
  local idl="${1:-off}"
  setsid nohup bash "$DIR/qs-refresh.sh" "$idl" >/dev/null 2>&1 9>&- &
  disown 2>/dev/null || true
}

reload_ambxst() {
  # Reinicia ambxst SOLO cuando la topología está estabilizada.
  #
  # POR QUÉ NO SE RECARGA ANTES: si el shell de ambxst arranca mientras se
  # deshabilita/habilita un monitor, Quickshell le entrega pantallas
  # transitorias con `name:null` y barra, marco y fondo se rompen con
  # 'Cannot read property ... of null' (verificado 2026-09-12). Arrancado
  # con la lista de pantallas ya estable, ambxst queda perfecto.
  local int="$1" ext="$2"
  [ -n "$int" ] || return 0
  setsid nohup bash "$0" ambxst-settle "$int" "$ext" >/dev/null 2>&1 9>&- &
  disown 2>/dev/null || true
}

wait_monitors_stable() {
  # Espera a que el conjunto de monitores deje de cambiar (>=3 lecturas
  # idénticas) antes de permitir que ambxst se reconstruya. Máx ~24s.
  local int="$1" ext="$2" prev="" stable=0 now=""
  for _ in $(seq 1 40); do
    now=$(timeout 5 hyprctl -j monitors all 2>/dev/null | jq -c '
      [.[] | {name, disabled}] as $m |
      ($m | map(select(.disabled != true) | .name)) as $on |
      {simple: ([$m[] | .name + "=" + (.disabled|tostring)] | sort)}
    ')
    if [ "$now" = "$prev" ] && [ -n "$now" ]; then
      stable=$((stable + 1))
      [ "$stable" -ge 3 ] && return 0
    else
      stable=0
    fi
    prev="$now"
    sleep 0.6
  done
  return 1
}

ambxst_after_settle() {
  # Subcomando desacoplado: espera estabilidad, reposa y recarga ambxst.
  # OJO: SIN reload durante el modo externo (ver apply() external); este
  # subcomando solo lo usan recover() y el watchdog ante cambios de desired.
  local int="$1" ext="$2"
  wait_monitors_stable "$int" "$ext" || { echo "ambxst-settle: topologia inestable, se omite el reload" >&2; exit 1; }
  sleep 1
  command -v ambxst >/dev/null 2>&1 && ambxst reload >/dev/null 2>&1 || true
  timeout 5 hyprctl eval 'hl.dsp.dpms("on")' >/dev/null 2>&1 || true
  restore_fullscreen
}

builtin_name() {
  timeout 5 hyprctl -j monitors all 2>/dev/null \
    | jq -r 'map(.name) | map(select(test("eDP|LVDS|panel|IDP"))) | .[0] // empty'
}

external_name() {
  timeout 5 hyprctl -j monitors all 2>/dev/null \
    | jq -r 'map(.name) | map(select(test("eDP|LVDS|panel|IDP") | not)) | .[0] // empty'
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
    sleep infinity >/dev/null 2>&1 9>&- &
  disown 2>/dev/null || true
  echo $! >"$LID_PID_FILE"
}

inhibit_stop() {
  [ -f "$LID_PID_FILE" ] || return 0
  local pid
  pid=$(cat "$LID_PID_FILE" 2>/dev/null || true)
  [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
  rm -f "$LID_PID_FILE"
}

watchdog_start() {
  local scale="${1:-1}" int_scale="${2:-1}"
  watchdog_stop
  [ -x "$WATCHDOG" ] || return 1
  DISPLAY_MENU_EXT_SCALE="$scale" DISPLAY_MENU_INT_SCALE="$int_scale" nohup "$WATCHDOG" >/dev/null 2>&1 9>&- &
  disown 2>/dev/null || true
  echo $! >"$WATCH_PID_FILE"
}

watchdog_stop() {
  # El pidfile puede apuntar a una copia ya muerta mientras queda otra viva
  # (p.ej. tras dos applies seguidos). Matar TODAS evita que una huérfana
  # re-aplique el layout viejo encima del nuevo (causa real de "el menú no
  # hace nada" y del HDMI que quedaba apagado). Se excluyen $$ y $PPID para
  # no matar al shell que invocó el script (p.ej. un test con el patrón en su
  # línea de comandos).
  local p
  for p in $(pgrep -f "display-lid-watchdog[.]sh" 2>/dev/null || true); do
    [ "$p" = "$$" ] && continue
    [ "$p" = "$PPID" ] && continue
    kill "$p" 2>/dev/null || true
  done
  rm -f "$WATCH_PID_FILE"
}

# Layout que el watchdog debe mantener (aplicado, no solo el último cambio);
# lo escribe apply() y recover(). El watchdog rectifica cualquier deriva
# (p.ej. ambxst re-enciende la eDP al recargar su shell).
desired_layout() { printf '%s\n' "$1" >"$DESIRED_FILE"; }

remember_fullscreen() {
  timeout 5 hyprctl -j clients 2>/dev/null \
    | jq -r '.[]|select(.mapped == true and .fullscreen != 0)|.address' >"$FS_FILE" 2>/dev/null || true
}

restore_fullscreen() {
  [ -s "$FS_FILE" ] || return 0
  local addr found state
  while IFS= read -r addr; do
    [ -n "$addr" ] || continue
    found=$(timeout 5 hyprctl -j clients 2>/dev/null \
      | jq -r --arg a "$addr" 'any(.address == $a)' || echo false)
    [ "$found" = true ] || continue
    state=$(timeout 5 hyprctl -j clients 2>/dev/null \
      | jq -r --arg a "$addr" '[.[]|select(.address == $a)|.fullscreen][0] // 0' || echo 0)
    [ "$state" = 0 ] || continue
    timeout 5 hyprctl dispatch "hl.dsp.focus({ window = \"address:$addr\" })" >/dev/null 2>&1 || true
    timeout 5 hyprctl dispatch "hl.dsp.window.fullscreen(1)" >/dev/null 2>&1 || true
  done <"$FS_FILE"
  rm -f "$FS_FILE"
}

schedule_fs_restore() {
  setsid nohup bash "$0" restore-fs "${1:-3}" >/dev/null 2>&1 9>&- &
  disown 2>/dev/null || true
}

# Posición explícita del externo a la derecha de la interna. "auto-right"
# puede ser ignorado por el parser nuevo de Hyprland 0.56 y dejar ambas
# pantallas en 0x0 (solape -> ventanas recortadas).
right_pos() {
  local w
  w=$(timeout 5 hyprctl -j monitors all 2>/dev/null \
        | jq -r --arg n "$1" '[.[]|select(.name == $n)|.width][0] // 1920' || true)
  printf '%sx0\n' "${w:-1920}"
}

mon_active() {
  [ -n "$1" ] || return 1
  timeout 5 hyprctl -j monitors all 2>/dev/null \
    | jq -r --arg n "$1" 'any(.name == $n and .disabled != true)' \
    || echo false
}

# ¿La pantalla externa está ACTIVA y a 0,0 (estado "solo externo" previo)?
ext_at_zero() {
  [ -n "$1" ] || return 1
  timeout 5 hyprctl -j monitors all 2>/dev/null \
    | jq -r --arg n "$1" 'any(.name == $n and .disabled != true and .x == 0 and .y == 0)' \
    || echo false
}

apply() {
  local layout="$1" int="$2" int_mode="$3" int_scale="$4" ext="$5" ext_mode="$6" ext_scale="$7" pos="${8:-auto-right}"
  int_mode="${int_mode:-preferred}"
  ext_mode="${ext_mode:-preferred}"
  int_scale="${int_scale:-1}"
  ext_scale="${ext_scale:-1}"
  printf '%s\n' "$int_scale" >"$INT_SCALE_FILE"

  # Parar el watchdog ANTES de anunciar el objetivo: si sigue vivo al cambiar
  # DESIRED_FILE, dispara su apply_layout en paralelo al nuestro y los dos
  # ext_cycle se entrelazan (el HDMI puede quedar disabled=true al final).
  # OJO: NO convertir mirror a extend aqui; el caso mirror) se aplica tal cual
  # (bug 2026-09-13: "Duplicar" via F8 extendia en vez de reflejar).
  guard_start
  watchdog_stop
  desired_layout "$layout"
  remember_fullscreen

  # Si venimos de "Solo externo" (TV activa en 0x0) y NO vamos a "Solo
  # externo", sacar la TV a auto-right ANTES de encender la eDP en 0x0:
  # jamás un instante con dos pantallas en la misma región (evita el aviso
  # nativo de Hyprland y fijar un estado transitorio tipo "extender").
  # OJO: para "laptop" NO se pre-mueve: su caso apaga la TV primero y
  # enciende la eDP después, sin transitar por un estado "extender".
  if [ "$layout" != external ] && [ "$layout" != laptop ] && [ -n "$ext" ] && [ "$(ext_at_zero "$ext")" = true ]; then
    enable_mon "$ext" "$ext_mode" "$(right_pos "$int")" "$ext_scale"
  fi

  case "$layout" in
    laptop)
      # TV OFF primero (si venía activa de "Solo externo"), luego eDP:
      # nunca un instante con ambas en pantalla ni un estado "extender".
      [ -n "$ext" ] && disable_mon "$ext" preferred "$(right_pos "$int")" 1
      enable_mon "$int" "$int_mode" "0x0" "$int_scale"
      ;;
    mirror)
      enable_mon "$int" "$int_mode" "0x0" "$int_scale"
      [ -n "$ext" ] && mirror_mon "$ext" "$ext_mode" "$ext_scale" "$int"
      ;;
    extend)
      enable_mon "$int" "$int_mode" "0x0" "$int_scale"
      # Ciclo off->on: (re)negocia el connector para que el HDMI vuelva a
      # tener wl_output ante los clientes (sin él, TV negra = "Hyprland vacío").
      ext_cycle "$ext" "$ext_mode" "$(right_pos "$int")" "$ext_scale"
      ;;
    external)
      # Transacción segura: NUNCA apagar la eDP antes de que el HDMI esté
      # activo y verificado dos veces. Primero se enciende el HDMI a la
      # derecha (la eDP sigue visible), luego se mueve a 0x0 y solo entonces
      # se apaga la eDP fuera del área (3840x0). Si algo falla, la eDP se
      # queda/recupera visible.
      ext_cycle "$ext" "$ext_mode" "$(right_pos "$int")" "$ext_scale"
      for _ in $(seq 1 12); do
        [ "$(mon_active "$ext")" = true ] && break
        sleep 0.25
      done
      if [ "$(mon_active "$ext")" != true ]; then
        enable_mon "$int" "$int_mode" "0x0" "$int_scale"
        disable_mon "$ext" preferred "$(right_pos "$int")" 1
        desired_layout laptop
        layout=laptop
        echo "display-menu: el externo no respondió; se mantuvo la interna" >&2
      else
        enable_mon "$ext" "$ext_mode" "0x0" "$ext_scale"
        sleep 0.35
        for _ in $(seq 1 8); do
          [ "$(mon_active "$ext")" = true ] && break
          sleep 0.25
        done
        if [ "$(mon_active "$ext")" != true ]; then
          enable_mon "$int" "$int_mode" "0x0" "$int_scale"
          disable_mon "$ext" preferred "$(right_pos "$int")" 1
          desired_layout laptop
          layout=laptop
          echo "display-menu: el externo falló al pasar a 0x0; se mantuvo la interna" >&2
        else
          disable_mon "$int" preferred "3840x0" "$int_scale"
        fi
      fi
      ;;
    *) usage ;;
  esac
  dpms_on

  # El watchdog mantiene el layout deseado en TODOS los modos (rectifica la
  # deriva que produce ambxst cuando su recarga crea superficies transitorias
  # sobre conectores recién deshabilitados y Hyprland los reactiva).
  inhibit_and_idle() {
    if [ "$1" = external ]; then
      inhibit_start
      idle_set on
    else
      inhibit_stop
      idle_set off
    fi
  }

  case "$layout" in
    external)
      inhibit_and_idle external
      watchdog_start "$ext_scale" "$int_scale" || true
      qs_refresh "on"
      ;;
    *)
      # El watchdog SOLO vive en "solo externo" (su propósito: mantener el HDMI
      # vivo y cubrir la tapa). En el resto de modos un watchdog corriendo ve el
      # DESIRED_FILE cambiar y re-aplica el layout (otro ciclo off->on + reload
      # de ambxst = parpadeo + doble recarga por modo). Se para explícitamente.
      inhibit_and_idle other
      watchdog_stop
      qs_refresh "off"
      ;;
  esac
  schedule_fs_restore 3
  return 0
}

recover() {
  remember_fullscreen
  inhibit_stop
  idle_set off
  local int ext int_scale
  int="$(builtin_name)"
  ext="$(external_name)"
  int_scale="$(cat "$INT_SCALE_FILE" 2>/dev/null || true)"
  int_scale="${int_scale:-1}"
  [ -n "$int" ] && enable_mon "$int" preferred "0x0" "$int_scale"
  [ -n "$ext" ] && ext_cycle "$ext" preferred "$(right_pos "$int")" 1 || true
  dpms_on
  desired_layout extend
  watchdog_stop
  reload_ambxst "$int" "$ext"
  qs_refresh "off"
  schedule_fs_restore 6
}

toggle() {
  qs -n -d -c "$CONFIG" >/dev/null 2>&1 || true
  for _ in $(seq 1 30); do
    if qs -c "$CONFIG" ipc call display ping >/dev/null 2>&1; then
      qs -c "$CONFIG" ipc call display toggle >/dev/null 2>&1 || true
      exit 0
    fi
    sleep 0.1
  done
  echo "display-menu: no se pudo arrancar quickshell" >&2
  exit 1
}

case "${1:-}" in
  query) hyprctl -j monitors all ;;
  apply) shift; [ "$#" -ge 4 ] || usage; take_lock || { echo "display-menu: apply en curso" >&2; exit 1; }; apply "$@" ;;
  recover) take_lock || { echo "display-menu: apply en curso" >&2; exit 1; }; recover ;;
  ambxst-settle) shift; [ "$#" -ge 2 ] && ambxst_after_settle "$@" || usage ;;
  restore-fs) shift; sleep "${1:-3}"; restore_fullscreen ;;
  watchdog)
    shift
    case "${1:-start}" in
      start) watchdog_start ;;
      stop) watchdog_stop ;;
      *) usage ;;
    esac
    ;;
  toggle) toggle ;;
  *) usage ;;
esac