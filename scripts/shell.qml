import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import QtQuick.Layouts

PanelWindow {
  id: root
  visible: true
  anchors {
    top: true
    left: true
  }
  implicitWidth: 1
  implicitHeight: 1
  color: "transparent"

  // --- ambxst theme ---
  readonly property color cBg: "#0f0d0c"
  readonly property color cSurface: "#161312"
  readonly property color cContainer: "#221f1e"
  readonly property color cHigh: "#2d2929"
  readonly property color cBorder: "#3c3838"
  readonly property color cLine: "#4a4645"
  readonly property color cText: "#e9e1df"
  readonly property color cDim: "#ccc5c4"
  readonly property color cPrimary: "#dfbfbc"
  readonly property color cOnPrimary: "#402b29"
  readonly property color cError: "#ffb4ab"
  readonly property int radius: 16
  readonly property string f: "Roboto Condensed"
  readonly property int fbase: 14

  property string selMode: "laptop"
  property string selExtMode: "preferred"
  property bool applying: false
  property bool loading: true
  property bool menuOpen: false
  property string statusText: ""
  property int _qcode: 0
  property var _extModeModel: []
  property var _modesByOutput: ({})

  component XText: Text {
    color: root.cText
    font.family: root.f
    font.pixelSize: root.fbase
    verticalAlignment: Text.AlignVCenter
  }

  function scriptPath() {
    return Qt.resolvedUrl("display.sh").toString().replace(/^file:\/\//, "")
  }

  function internalMonitor() {
    for (var i = 0; i < monitors.count; ++i) {
      var m = monitors.get(i)
      if (m.mkind === "laptop") return m
    }
    return null
  }

  function externalMonitor() {
    for (var i = 0; i < monitors.count; ++i) {
      var m = monitors.get(i)
      if (m.mkind === "ext") return m
    }
    return null
  }

  function activeMonitorCount() {
    var n = 0
    for (var i = 0; i < monitors.count; ++i)
      if (monitors.get(i).mactive) n++
    return n
  }

  function matchMode(m, w, h) {
    var prefix = w + "x" + h + "@"
    for (var i = 0; i < m.availableModes.length; ++i)
      if (m.availableModes[i].indexOf(prefix) === 0) return m.availableModes[i]
    return ""
  }

  function parseMonitors(raw) {
    monitors.clear()
    var arr = new Array()
    try {
      var data = JSON.parse(raw)
      if (Array.isArray(data)) arr = data
    } catch (e) { console.warn("display-menu: JSON inválido", e) }
    for (var i = 0; i < arr.length; ++i) {
      var m = arr[i]
      var builtin = /eDP|LVDS|panel|IDP/i.test(m.name)
      var enabled = !m.disabled
      var mirror = (m.mirrorOf === "none" || m.mirrorOf === undefined ||
                    m.mirrorOf === "") ? "" : String(m.mirrorOf)
      var ritmo = (enabled && m.width > 0) ? matchMode(m, m.width, m.height) : ""
      var modeTxt = ""
      if (mirror !== "") {
        modeTxt = "Duplicada"
      } else if (!enabled) {
        modeTxt = "Desactivada"
      } else {
        modeTxt = m.width + "×" + m.height
        if (ritmo && ritmo.indexOf("@") !== -1) {
          var rz = ritmo.split("@").pop().replace("Hz", "")
          if (rz.indexOf(".") !== -1)
            rz = rz.replace(/0+$/, "").replace(/\.$/, "")
          modeTxt += " · " + rz + "Hz"
        }
      }
      _modesByOutput[m.name] = m.availableModes || []
      monitors.append({
        mname: m.name,
        mkind: builtin ? "laptop" : "ext",
        mwidth: m.width, mheight: m.height,
        mscale: m.scale,
        mrate: ritmo,
        mactive: enabled,
        mmirror: mirror,
        mfocused: !!m.focused,
        mpx: m.x || 0, mpy: m.y || 0,
        mphysw: m.physicalWidth || 0, mphysh: m.physicalHeight || 0,
        mtext: modeTxt
      })
    }
    loading = false
    buildExtModes()
    selMode = detectMode()
    if (menuOpen) centerMenuOnFocused()
  }

  function detectMode() {
    var int = internalMonitor()
    if (!int) return "laptop"
    var ext = externalMonitor()
    if (!ext) return int.mactive ? "laptop" : "external"
    if (!int.mactive) return "external"
    if (!ext.mactive) return "laptop"
    if (ext.mmirror !== "") return "mirror"
    return "extend"
  }

  function modeLabel(m) {
    if (m === "laptop") return "Solo portátil"
    if (m === "mirror") return "Duplicar"
    if (m === "extend") return "Extender"
    if (m === "external") return "Solo externo"
    return m
  }

  function buildExtModes() {
    var ext = externalMonitor()
    if (!ext) { _extModeModel = []; return }
    _extModeModel = (_modesByOutput[ext.mname] || []).slice()
    if (selExtMode === "preferred" || !selExtMode ||
        _extModeModel.indexOf(selExtMode) === -1) {
      selExtMode = "preferred"
    }
  }

  function ppiOfDims(w, h, mmw, mmh) {
    if (!w || !h || !mmw || !mmh || mmw <= 0 || mmh <= 0) return 0
    var diagMm = Math.sqrt(mmw * mmw + mmh * mmh)
    if (diagMm <= 0) return 0
    return Math.sqrt(w * w + h * h) / (diagMm / 25.4)
  }

  function ppiOf(m) {
    return m ? ppiOfDims(m.mwidth, m.mheight, m.mphysw, m.mphysh) : 0
  }

  function modeDims(m, mode) {
    var d = String(mode || "").match(/^(\d+)x(\d+)/)
    if (d) return [Number(d[1]), Number(d[2])]
    return [m ? m.mwidth : 0, m ? m.mheight : 0]
  }

  function scaleForMode(m, mode) {
    if (!m) return "1"
    var int = internalMonitor()
    var pi = ppiOf(int)
    if (!pi) return "1"
    var d = modeDims(m, mode)
    var pm = ppiOfDims(d[0], d[1], m.mphysw, m.mphysh)
    if (!pm) return "1"
    var s = (Number(int.mscale) || 1) * pm / pi
    if (!isFinite(s) || s <= 0) return "1"
    s = Math.max(0.75, s)
    s = Math.round(s * 20) / 20
    return String(Math.min(1.5, Math.max(0.5, s)))
  }

  function intModePass() {
    var int = internalMonitor()
    if (!int) return "preferred"
    return int.mrate || "preferred"
  }

  function intScalePass() {
    var int = internalMonitor()
    return String(int ? (Number(int.mscale) || 1) : 1)
  }

  function extModePass() { return selExtMode || "preferred" }

  function extScalePass() {
    return scaleForMode(externalMonitor(), selExtMode)
  }

  function posPass() { return "auto-right" }

  function refresh() {
    loading = true
    queryProc.command = [scriptPath(), "query"]
    queryProc.running = true
  }

  function applyNow() {
    var int = internalMonitor()
    var ext = externalMonitor()
    if (!int) { statusText = "Sin pantalla interna"; return }
    if ((selMode === "mirror" || selMode === "extend" || selMode === "external") && !ext) {
      statusText = "No hay pantalla externa"
      return
    }
    closeMenu()
    applying = true
    statusText = "Aplicando…"
    var args = ["apply", selMode, int.mname, intModePass(), intScalePass()]
    if (ext) args.push(ext.mname, extModePass(), extScalePass(), posPass())
    else args.push("", "", "", "")
    applyProc.command = [scriptPath()].concat(args)
    applyProc.running = true
    applyGuard.restart()
  }

  function setMode(m) { selMode = m; applyNow() }

  function cycleExtMode() {
    var ext = externalMonitor()
    if (!ext) return
    var list = _extModeModel
    if (!list.length) { statusText = "Sin modos disponibles"; return }
    var idx = list.indexOf(selExtMode)
    var next = list[(idx + 1) % list.length] || list[0]
    selExtMode = next
    applyNow()
  }

  function shortMode() {
    if (!selExtMode || selExtMode === "preferred") return "auto"
    return selExtMode.replace(/\.00Hz$/, "Hz").replace(/00Hz$/, "Hz")
  }

  function focusedMonitor() {
    for (var i = 0; i < monitors.count; ++i) {
      var m = monitors.get(i)
      if (m.mfocused) return m
    }
    return null
  }

  function screenByOutput(name) {
    var list = Quickshell.screens
    for (var i = 0; i < list.length; ++i) {
      var s = list[i]
      if (s && s.name === name) return s
    }
    return null
  }

  function centerMenuOnFocused() {
    var base = root.screen
    if (!base) return
    var target = base
    var f = focusedMonitor()
    if (f) {
      var sc = screenByOutput(f.mname)
      if (sc) target = sc
    }
    menu.anchor.rect.x = target.x - base.x + target.width / 2 - menu.implicitWidth / 2
    menu.anchor.rect.y = target.y - base.y + target.height / 2 - menu.implicitHeight / 2
  }

  function openMenu() {
    centerMenuOnFocused()
    menuOpen = true
    grabTimer.restart()
  }

  function closeMenu() {
    menuOpen = false
    grab.active = false
  }

  function toggle() {
    if (menuOpen) { closeMenu(); return }
    refresh()
    selMode = detectMode()
    openMenu()
  }

  Timer {
    id: grabTimer
    interval: 80
    running: false
    repeat: false
    onTriggered: grab.active = menu.visible
  }

  HyprlandFocusGrab {
    id: grab
    windows: [menu]
    onCleared: menuOpen = false
  }

  Process {
    id: queryProc
    running: false
    stdout: StdioCollector {
      id: queryOut
    }
    stderr: StdioCollector {
      id: queryErr
    }
    onExited: (code) => {
      _qcode = code
      if (code === 0) parseMonitors(queryOut.text)
      else statusText = "Error al consultar: " + queryErr.text.trim()
    }
  }

  Process {
    id: applyProc
    running: false
    stderr: StdioCollector {
      id: applyErr
    }
    onExited: (code) => {
      applyGuard.stop()
      applying = false
      if (code === 0) {
        statusText = "Listo"
        pollTimer.restart()
      } else {
        statusText = "Error: " + applyErr.text.trim()
      }
      reopenTimer.restart()
    }
  }

  Timer {
    id: applyGuard
    interval: 25000
    running: false
    repeat: false
    onTriggered: {
      if (!root.applying) return
      applyProc.running = false
      root.applying = false
      root.statusText = "Tiempo de espera agotado"
    }
  }

  Timer {
    id: pollTimer
    interval: 350
    running: false
    repeat: false
    onTriggered: refresh()
  }

  Timer {
    id: reopenTimer
    interval: 600
    running: false
    repeat: false
    onTriggered: openMenu()
  }

  IpcHandler {
    id: ipc
    target: "display"
    function toggle(): void {
      root.toggle()
    }
    function ping(): string {
      return "pong"
    }
    function debugstate(): string {
      var sc = root.screen ? root.screen.name : "null"
      return "open=" + menuOpen + " visible=" + menu.visible +
             " size=" + Math.round(menu.implicitWidth) + "x" + Math.round(menu.implicitHeight) +
             " screen=" + sc + " count=" + monitors.count +
             " anchor=" + Math.round(menu.anchor.rect.x) + "," + Math.round(menu.anchor.rect.y)
    }
    function menustate(): string {
      return menuOpen ? "open" : "closed"
    }
    function setExternalInhibit(on: string): void {
      root.setIdleGuard(on)
    }
    function applymode(mode: string): void {
      root.setMode(mode)
    }
    function externalinhibit(): string {
      return idleGuard.enabled ? "on" : "off"
    }
  }

  // Inhibidor global de idle (verificación del compositor):
  // mientras "solo externo" está activo, el sistema jamás se marca como
  // "idle" por lo que NO se atenúa, bloquea, apaga la pantalla ni suspende
  // (ambxst dispara esas acciones con sus listeners de idle: 150s/300s/330s/1800s).
  IdleInhibitor {
    id: idleGuard
    window: root
    enabled: false
  }

  function setIdleGuard(on) {
    idleGuard.enabled = on === true || on === "true" || on === 1 || on === "on"
  }

  ListModel { id: monitors }

  PopupWindow {
    id: menu
    implicitWidth: 320
    implicitHeight: col.implicitHeight + 40
    visible: menuOpen
    color: "transparent"
    anchor.window: root
    onVisibleChanged: if (!visible) { menuOpen = false; grab.active = false }

    Rectangle {
      anchors.fill: parent
      radius: root.radius
      color: root.cBg
      border.color: root.cBorder
      border.width: 1

      MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.NoButton
      }

      ColumnLayout {
        id: col
        anchors.fill: parent
        anchors.margins: 20
        spacing: 14

        RowLayout {
          Layout.fillWidth: true
          spacing: 12
          XText {
            text: "Pantallas"
            font.pixelSize: 17
            font.weight: Font.DemiBold
            Layout.fillWidth: true
          }
          XText {
            text: root.activeMonitorCount() === 1 ? "1 monitor"
                  : root.activeMonitorCount() + " monitores"
            color: root.cDim
            font.pixelSize: 12
          }
          XText {
            text: "✕"
            font.pixelSize: 15
            color: root.cDim
            Layout.preferredWidth: 22
            horizontalAlignment: Text.AlignHCenter
            MouseArea {
              anchors.fill: parent
              cursorShape: Qt.PointingHandCursor
              onClicked: root.closeMenu()
            }
          }
        }

        Rectangle {
          Layout.fillWidth: true
          height: 1
          color: root.cLine
        }

        GridLayout {
          Layout.fillWidth: true
          columns: 2
          rowSpacing: 10
          columnSpacing: 10

          component ModeTile: Rectangle {
            id: tile
            property string glyph
            property string label
            property string mvalue
            property bool msel: false
            property bool menabled: true
            Layout.fillWidth: true
            Layout.preferredWidth: 134
            Layout.preferredHeight: 62
            radius: root.radius - 4
            color: msel ? root.cPrimary : (tileMouse.containsMouse && menabled ? root.cHigh : root.cContainer)
            border.color: msel ? root.cPrimary : root.cLine
            border.width: 1
            opacity: menabled ? 1 : 0.35
            MouseArea {
              id: tileMouse
              anchors.fill: parent
              hoverEnabled: true
              enabled: menabled && !root.applying
              cursorShape: Qt.PointingHandCursor
              onClicked: root.setMode(mvalue)
            }
            RowLayout {
              anchors.fill: parent
              anchors.leftMargin: 12
              anchors.rightMargin: 12
              spacing: 10
              XText {
                text: glyph
                font.pixelSize: 20
                color: msel ? root.cOnPrimary : (tileMouse.containsMouse && menabled ? root.cText : root.cDim)
              }
              XText {
                Layout.fillWidth: true
                text: label
                font.weight: Font.DemiBold
                font.pixelSize: 13
                color: msel ? root.cOnPrimary : root.cText
                elide: Text.ElideRight
                wrapMode: Text.WordWrap
                maximumLineCount: 2
              }
            }
          }

          ModeTile {
            glyph: "◖"
            label: "Solo portátil"
            mvalue: "laptop"
            msel: root.selMode === "laptop"
          }
          ModeTile {
            glyph: "⧉"
            label: "Duplicar"
            mvalue: "mirror"
            msel: root.selMode === "mirror"
            menabled: !!root.externalMonitor()
          }
          ModeTile {
            glyph: "⇥"
            label: "Extender"
            mvalue: "extend"
            msel: root.selMode === "extend"
            menabled: !!root.externalMonitor()
          }
          ModeTile {
            glyph: "▨"
            label: "Solo externo"
            mvalue: "external"
            msel: root.selMode === "external"
            menabled: !!root.externalMonitor()
          }
        }

        Rectangle {
          Layout.fillWidth: true
          height: 1
          color: root.cLine
        }

        RowLayout {
          Layout.fillWidth: true
          spacing: 12

          Rectangle {
            id: extCycle
            visible: !!root.externalMonitor()
            Layout.preferredWidth: 168
            Layout.preferredHeight: 34
            radius: 9
            color: root.cContainer
            border.color: root.cLine
            border.width: 1
            RowLayout {
              anchors.fill: parent
              anchors.leftMargin: 12
              anchors.rightMargin: 10
              spacing: 8
              XText {
                text: "▨"
                font.pixelSize: 13
                color: root.cDim
              }
              XText {
                Layout.fillWidth: true
                text: root.externalMonitor() ? root.externalMonitor().mname + " " + root.shortMode() + " · " + root.extScalePass() + "x" : ""
                color: root.cText
                font.pixelSize: 13
                elide: Text.ElideMiddle
              }
              XText {
                text: "▾"
                font.pixelSize: 11
                color: root.cDim
              }
            }
            MouseArea {
              anchors.fill: parent
              enabled: !root.applying
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.cycleExtMode()
            }
          }

          XText {
            Layout.fillWidth: true
            text: root.statusText !== "" ? root.statusText
                  : "Modo: " + root.modeLabel(root.detectMode())
            color: root.statusText === "Listo" ? root.cPrimary :
                   root.statusText.indexOf("Error") === 0 ? root.cError : root.cDim
            font.pixelSize: 12
            elide: Text.ElideRight
          }
        }
      }
    }

    Shortcut {
      sequence: "Escape"
      onActivated: root.closeMenu()
    }
  }
}