pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.modules.services
import qs.modules.globals
import qs.modules.components
import qs.modules.theme
import qs.config

Item {
    id: root

    readonly property string modId: "aron.hdmi-display"

    required property var bar

    property bool vertical: bar.orientation === "vertical"
    property bool isHovered: false
    property bool layerEnabled: true

    property real radius: 0
    property real startRadius: radius
    property real endRadius: radius

    // Popup visibility state
    property bool popupOpen: displayPopup.isOpen

    // --- Monitor state (refreshed from `hyprctl -j monitors all`) ---
    property var monitors: []
    property string statusText: ""
    property bool applying: false
    property string selExtMode: "preferred"
    property bool loaded: false

    // Verificación post-aplicación: el estado real de Hyprland puede tardar
    // ~1s en asentarse (ciclo off->on del HDMI). Repetimos la consulta hasta
    // confirmar el modo objetivo para que la UI no muestre un estado
    // transitorio ("Solo portátil" justo al aplicar "Extender").
    property string _verifyLayout: ""
    property int _verifyTries: 0

    // --- Mod settings (ModsService) ---
    property bool idleInhibitExternal: true

    Layout.preferredWidth: 36
    Layout.preferredHeight: 36
    Layout.maximumWidth: 36
    Layout.maximumHeight: 36
    Layout.fillWidth: vertical
    Layout.fillHeight: !vertical

    HoverHandler {
        onHoveredChanged: root.isHovered = hovered
    }

    // ── Settings ────────────────────────────────────────────────────────────
    Component.onCompleted: {
        refresh()
        ModsService.getSettings(root.modId, (result, error) => {
            if (!error && result && result.values &&
                typeof result.values.idleInhibitExternal === "boolean") {
                root.idleInhibitExternal = result.values.idleInhibitExternal;
                root.syncIdleInhibit();
            }
        })
    }

    Connections {
        target: ModsService
        function onSettingChanged(modId, key, value) {
            if (modId === root.modId && key === "idleInhibitExternal") {
                root.idleInhibitExternal = value;
                root.syncIdleInhibit();
            }
        }
    }

    // ── Monitor helpers ─────────────────────────────────────────────────────
    function isBuiltin(m) {
        return /eDP|LVDS|panel|IDP/i.test(m.name);
    }

    function internalMonitor() {
        for (var i = 0; i < monitors.length; ++i) {
            if (isBuiltin(monitors[i])) return monitors[i];
        }
        return null;
    }

    function externalMonitor() {
        for (var i = 0; i < monitors.length; ++i) {
            if (!isBuiltin(monitors[i])) return monitors[i];
        }
        return null;
    }

    function enabled(m) {
        return m !== null && !m.disabled;
    }

    function activeCount() {
        var n = 0;
        for (var i = 0; i < monitors.length; ++i)
            if (enabled(monitors[i])) n++;
        return n;
    }

    function scriptPath() {
        return Quickshell.env("HOME") + "/.config/quickshell/display-menu/display.sh";
    }

    function syncIdleInhibit() {
        GlobalStates.externalIdleInhibit =
            root.idleInhibitExternal && root.detectMode() === "external";
    }

    function extAvailable() {
        return externalMonitor() !== null;
    }

    function scaleOf(m) {
        return (m && m.scale && m.scale > 0) ? m.scale : 1;
    }

    function ppiOfDims(w, h, mmw, mmh) {
        if (!w || !h || !mmw || !mmh || mmw <= 0 || mmh <= 0) return 0;
        var diagMm = Math.sqrt(mmw * mmw + mmh * mmh);
        if (diagMm <= 0) return 0;
        return Math.sqrt(w * w + h * h) / (diagMm / 25.4);
    }

    function ppiOf(m) {
        return m ? ppiOfDims(m.width, m.height, m.physicalWidth, m.physicalHeight) : 0;
    }

    function modeDims(m, mode) {
        var d = String(mode || "").match(/^(\d+)x(\d+)/);
        if (d) return [Number(d[1]), Number(d[2])];
        return [m ? m.width : 0, m ? m.height : 0];
    }

    function extScalePass() {
        var ext = externalMonitor();
        var int = internalMonitor();
        if (!ext || !int) return "1";
        var pi = ppiOf(int);
        if (!pi) return "1";
        var d = modeDims(ext, root.selExtMode);
        var pm = ppiOfDims(d[0], d[1], ext.physicalWidth, ext.physicalHeight);
        if (!pm) return "1";
        var s = scaleOf(int) * pm / pi;
        if (!isFinite(s) || s <= 0) return "1";
        s = Math.max(0.75, s);
        s = Math.round(s * 20) / 20;
        return String(Math.min(1.5, Math.max(0.5, s)));
    }

    function matchMode(m, w, h) {
        var prefix = w + "x" + h + "@";
        if (!m.availableModes) return "";
        for (var i = 0; i < m.availableModes.length; ++i) {
            if (m.availableModes[i].indexOf(prefix) === 0)
                return m.availableModes[i];
        }
        return "";
    }

    function intModePass() {
        var int = internalMonitor();
        if (!int || !enabled(int) || int.width <= 0) return "preferred";
        var ritmo = matchMode(int, int.width, int.height);
        return ritmo || "preferred";
    }

    function extModePass() {
        return root.selExtMode && root.selExtMode !== "" ? root.selExtMode : "preferred";
    }

    // Hyprland reporta mirrorOf como el ÍNDICE numérico del monitor origen
    // (p.ej. 0) cuando el externo está reflejando, y null/ausente si no.
    // En JS `0` es falsy: un check de truthiness creía que no había mirror
    // y la UI mostraba "Extender" con el modo duplicado ya activo.
    function isMirroring(m) {
        if (!m || m.mirrorOf === null || m.mirrorOf === undefined) return false;
        var s = String(m.mirrorOf);
        return s !== "" && s !== "none" && s !== "null";
    }

    function detectMode() {
        var int = internalMonitor();
        if (!int) return "laptop";
        var ext = externalMonitor();
        if (!ext) return enabled(int) ? "laptop" : "external";
        if (!enabled(int)) return "external";
        if (!enabled(ext)) return "laptop";
        if (isMirroring(ext)) return "mirror";
        return "extend";
    }

    function modeLabel(m) {
        if (m === "laptop") return "Solo portátil";
        if (m === "mirror") return "Duplicar";
        if (m === "extend") return "Extender";
        if (m === "external") return "Solo externo";
        return "";
    }

    function shortMode() {
        var m = root.selExtMode;
        if (!m || m === "preferred") return "auto";
        return m.replace(/\.00Hz$/, "Hz").replace(/00Hz$/, "Hz");
    }

    // Etiqueta del chip del HDMI: nombre + modo ("auto" = el que prefiera la
    // TV). Si el conector está conectado pero apagado, se indica explícitamente.
    function extChipLabel() {
        var ext = externalMonitor();
        if (!ext) return "";
        var base = ext.name + " · " + root.shortMode() + " · " + root.extScalePass() + "x";
        return root.enabled(ext) ? base : base + " · apagada";
    }

    function extModeList() {
        var ext = externalMonitor();
        if (!ext) return [];
        return ["preferred"].concat(ext.availableModes || []);
    }

    function cycleExtMode() {
        var ext = externalMonitor();
        if (!ext) {
            root.statusText = "No hay pantalla externa";
            return;
        }
        var list = extModeList();
        if (list.length <= 1) {
            root.statusText = "Sin modos disponibles";
            return;
        }
        var idx = list.indexOf(root.selExtMode);
        if (idx === -1) idx = 0;
        root.selExtMode = list[(idx + 1) % list.length];
        applyMode(detectMode());
    }

    // ── Query ───────────────────────────────────────────────────────────────
    // hyprctl puede colgarse transitoriamente; un timeout lo impide.
    function refresh() {
        queryProc.command = ["bash", "-c", "timeout 5 hyprctl -j monitors all"];
        queryProc.running = true;
    }

    function parseMonitors(raw) {
        var ok = false;
        try {
            var data = JSON.parse(raw);
            root.monitors = Array.isArray(data) ? data : [];
            ok = true;
        } catch (e) {
            root.monitors = [];
            root.statusText = "Error al leer monitores";
        }
        root.loaded = true;
        if (!ok) return;

        root.statusText = "";
        if (root.selExtMode === "preferred" ||
            extModeList().indexOf(root.selExtMode) === -1) {
            root.selExtMode = "preferred";
        }
        root.syncIdleInhibit();

        // Verificación post-aplicación: reconciliar la UI con el estado real
        // (el ciclo off->on del HDMI tarda en asentarse; si consultamos en
        // mitad de la transición el panel cataloga "laptop" aunque el objetivo
        // era "extend" y parece que "no se puso").
        if (root._verifyLayout !== "") {
            var target = root._verifyLayout;
            var actual = detectMode();
            root._verifyTries -= 1;
            if (actual === target) {
                root._verifyLayout = "";
                root.statusText = "Listo";
            } else if (root._verifyTries <= 0) {
                root._verifyLayout = "";
                root.statusText = "Aplicado · estado actual: " + root.modeLabel(actual);
            } else {
                settleTimer.start();
            }
        }
    }

    Process {
        id: queryProc
        running: false
        stdout: StdioCollector {
            id: queryOut
        }
        onExited: (code) => {
            if (code === 0) {
                parseMonitors(queryOut.text);
            } else {
                root.statusText = "Error al consultar los monitores";
                root._verifyLayout = "";
            }
        }
    }

    Timer {
        id: settleTimer
        interval: 400
        running: false
        repeat: false
        onTriggered: root.refresh()
    }

    // ── Comandos Hyprland ───────────────────────────────────────────────────
    // Nota: `hyprctl dispatch dpms on` está ROTO en Hyprland 0.56 (sale con
    // código 7: error de Lua). El control de DPMS que funciona es
    //   hyprctl eval 'hl.dsp.dpms("on")'
    // Todo comando va con timeout para que un socket colgado no deje la UI
    // "Aplicando…" para siempre ni bloquee el apply.
    function monSpec(out, mode, pos, scale, disabled, mirror) {
        return 'hl.monitor( { output = "' + out + '", mode = "' + mode + '", position = "' + pos
            + '", scale = ' + scale + ', disabled = ' + disabled + ', mirror = "' + mirror + '" } )';
    }

    function evalCmd(obj) {
        return "timeout 5 hyprctl eval '" + obj + "' >/dev/null 2>&1";
    }

    function dpmsOn() {
        return evalCmd('hl.dsp.dpms("on")');
    }

    // ── Apply ───────────────────────────────────────────────────────────────
    // Genera un script bash robusto que:
    //   * NO apaga una pantalla antes de encender la siguiente (garantía de
    //     que nunca te quedas a negro).
    //   * Re-negocia el HDMI con un ciclo off->on SOLO cuando el externo está
    //     apagado (Hyprland 0.56 solo anuncia el wl_output del HDMI tras
    //     re-negociar el connector).
    //   * En "Solo externo" solo desactiva la pantalla interna después de
    //     Verificar que el HDMI responde; si no, mantiene la interna.
    //   * Reporta en stderr el motivo concreto si algo falla.
    function buildScript(layout) {
        var int = internalMonitor();
        var ext = externalMonitor();
        if (!int) return "";
        var intMode = intModePass();
        var intScale = scaleOf(int);
        var extMode = extModePass();
        var extScale = ext ? scaleOf(ext) : 1;
        var extPos = (layout === "mirror" || layout === "external") ? "0x0" : "auto-right";
        var cmds = [];

        cmds.push("set +e; ERR=\"\"");

        // Este mod asume el control del estado de pantallas: si el watchdog de
        // display-menu (solo-externo) quedó vivo de una sesión F8 anterior,
        // vería el DESIRED_FILE cambiar y re-aplicaría el layout con un ciclo
        // off->on + `ambxst reload` (parpadeo + shell recargado por modo).
        // Matarlo aquí evita el doble work; display.sh lo re-arranca cuando
        // toca "Solo externo" vía el menú F8 (ver apply()).
        cmds.push("pkill -f 'display-lid-watchdog[.]sh' 2>/dev/null || true");

        if (layout === "external" && ext) {
            // NUNCA dos activos en la misma región: primero se SACA la eDP del
            // área (3840x0), luego la TV pasa a 0x0 y se comprueba que responde
            // y SOLO entonces se apaga la eDP. Si la TV no responde, la eDP
            // vuelve a 0x0 (nunca te quedas sin imagen). Esto evita el aviso
            // nativo de Hyprland por solape de monitores ("monitor layout is
            // set up incorrectly").
            cmds.push(evalCmd(monSpec(int.name, intMode, "3840x0", intScale, false, "")));
            if (!enabled(ext)) {
                cmds.push(evalCmd(monSpec(ext.name, "preferred", "0x0", extScale, true, "")));
                cmds.push("sleep 0.5");
            }
            cmds.push(evalCmd(monSpec(ext.name, extMode, "0x0", extScale, false, "")));
            cmds.push("sleep 0.4");
            cmds.push("EXTNAME=\"" + ext.name + "\"");
            cmds.push("EV_ACT=$(timeout 5 hyprctl -j monitors all 2>/dev/null | jq -r --arg n \"$EXTNAME\" 'any(.name==$n and .disabled!=true)')");
            cmds.push("if [ \"$EV_ACT\" = true ]; then " + evalCmd(monSpec(int.name, "preferred", "3840x0", 1, true, "")) + "; else " + evalCmd(monSpec(int.name, intMode, "0x0", intScale, false, "")) + "; echo 'La pantalla externa no responde; se restaura la interna.' >&2; ERR=\"external-no-response\"; fi");
        } else {
            // Desde la interna, encender la interna ANTES de cualquier otra
            // cosa (nunca sin imagen); pero si venimos de "Solo externo" (o de
            // otro modo con la TV activa en 0x0), se evita que eDP y TV se
            // solapen ni un instante (aviso nativo de Hyprland) y que se
            // registre un estado transitorio "extender":
            //   * laptop: TV OFF primero y luego eDP; si la eDP no responde,
            //             se restaura la TV (nunca sin imagen).
            //   * extend/mirror: se saca la TV a auto-right antes de encender
            //                     la eDP en 0x0.
            var extFromExternal = !!(ext && enabled(ext) && (ext.x === 0 && ext.y === 0));
            if (layout === "laptop" && extFromExternal) {
                cmds.push(evalCmd(monSpec(ext.name, "preferred", "auto-right", 1, true, "")));
                cmds.push(evalCmd(monSpec(int.name, intMode, "0x0", intScale, false, "")));
                cmds.push("INTNAME=\"" + int.name + "\"");
                cmds.push("IV_ACT=$(timeout 5 hyprctl -j monitors all 2>/dev/null | jq -r --arg n \"$INTNAME\" 'any(.name==$n and .disabled!=true)')");
                cmds.push("if [ \"$IV_ACT\" != true ]; then " + evalCmd(monSpec(ext.name, "preferred", "auto-right", 1, false, "")) + "; echo 'La eDP no respondió; se restaura la externa.' >&2; ERR=\"int-no-response\"; fi");
            } else if (layout !== "mirror" && extFromExternal) {
                cmds.push(evalCmd(monSpec(ext.name, extMode, "auto-right", extScale, false, "")));
                cmds.push(evalCmd(monSpec(int.name, intMode, "0x0", intScale, false, "")));
            } else {
                cmds.push(evalCmd(monSpec(int.name, intMode, "0x0", intScale, false, "")));
            }
            if (layout === "mirror" && ext) {
                cmds.push(evalCmd(monSpec(ext.name, extMode, "0x0", extScale, false, int.name)));
            } else if (layout === "extend" && ext) {
                if (!enabled(ext)) {
                    cmds.push(evalCmd(monSpec(ext.name, "preferred", extPos, extScale, true, "")));
                    cmds.push("sleep 0.5");
                    cmds.push(evalCmd(monSpec(ext.name, extMode, extPos, extScale, false, "")));
                } else {
                    cmds.push(evalCmd(monSpec(ext.name, extMode, extPos, extScale, false, "")));
                }
            } else if (layout === "laptop" && ext) {
                cmds.push(evalCmd(monSpec(ext.name, "preferred", "auto-right", 1, true, "")));
            }
        }

        cmds.push(dpmsOn());
        cmds.push("[ -n \"$ERR\" ] && { echo \"$ERR\" >&2; exit 1; }");
        cmds.push("exit 0");
        return cmds.join("; ");
    }

    function writeDesired(layout) {
        // Coordina con el watchdog de display-menu (if present): el layout que
        // mantenemos es el que pedimos aquí.
        var file = runtimeDir() + "/display-desired-layout";
        writeProc.command = ["bash", "-c",
            "mkdir -p '" + runtimeDir() + "' 2>/dev/null; " +
            "printf '%s\\n' '" + layout + "' > '" + file + "'"];
        writeProc.running = true;
    }

    function ensureInternal() {
        // Red de seguridad tras un fallo: re-encender la pantalla interna y
        // forzar DPMS on para que la laptop NUNCA se quede a negro.
        var int = internalMonitor();
        if (!int) return;
        var script = evalCmd(monSpec(int.name, "preferred", "0x0", 1, false, "")) + "; " +
                     dpmsOn() + "; exit 0";
        ensureProc.command = ["bash", "-c", script];
        ensureProc.running = true;
    }

    function applyMode(layout) {
        if (root.applying) return;
        var int = internalMonitor();
        if (!int) {
            root.statusText = "Sin pantalla interna";
            return;
        }
        if ((layout === "mirror" || layout === "extend" || layout === "external") && !extAvailable()) {
            root.statusText = "No hay pantalla externa conectada";
            return;
        }
        var ext = externalMonitor();
        var args = [scriptPath(), "apply", layout, int.name,
                    intModePass(), String(scaleOf(int))];
        if (ext) args.push(ext.name, extModePass(), extScalePass(), "auto-right");
        else args.push("", "", "", "");
        root.applying = true;
        root.statusText = "Aplicando…";
        if (layout === "external" && root.idleInhibitExternal) inhibitStart();
        else inhibitStop();
        applyProc.intendedLayout = layout;
        applyProc.command = args;
        applyProc.running = true;
        applyGuard.restart();
    }

    Process {
        id: applyProc
        property string intendedLayout: ""
        running: false
        stderr: StdioCollector {
            id: applyErr
        }
        onExited: (code) => {
            applyGuard.stop();
            root.applying = false;
            if (code === 0) {
                root.statusText = "Aplicando…";
                root._verifyLayout = root.intendedLayout;
                root._verifyTries = 8;
                settleTimer.start();
            } else {
                var msg = applyErr.text.trim();
                root.statusText = msg !== "" ? ("Error: " + msg) : "Error al aplicar";
                root._verifyLayout = "";
                // Nunca dejar la laptop sin imagen: recuperación automática.
                ensureInternal();
            }
        }
    }

    Timer {
        id: applyGuard
        interval: 30000
        running: false
        repeat: false
        onTriggered: {
            if (!root.applying) return
            applyProc.running = false
            root.applying = false
            root.statusText = "Tiempo de espera agotado"
        }
    }

    Process {
        id: ensureProc
        running: false
    }

    Process {
        id: writeProc
        running: false
    }

    // ── Idle inhibition (solo externo) ──────────────────────────────────────
    function runtimeDir() {
        return Quickshell.env("XDG_RUNTIME_DIR") || "/tmp";
    }

    function inhibitStart() {
        var pidfile = runtimeDir() + "/display-mod-inhibit.pid";
        // Sin pkill: matar por pidfile evita que el propio bash coincida con -f.
        inhibitProcStart.command = ["bash", "-c",
            'if [ -f "' + pidfile + '" ]; then kill "$(cat "' + pidfile + '")" 2>/dev/null; rm -f "' + pidfile + '"; fi; ' +
            '(nohup systemd-inhibit --what=sleep:handle-lid-switch --mode=block ' +
            '--who=display-mod --why="Modo solo externo" sleep infinity >/dev/null 2>&1 & ' +
            'echo $! > "' + pidfile + '")'];
        inhibitProcStart.running = true;
    }

    function inhibitStop() {
        var pidfile = runtimeDir() + "/display-mod-inhibit.pid";
        inhibitProcStop.command = ["bash", "-c",
            'if [ -f "' + pidfile + '" ]; then ' +
            'kill "$(cat "' + pidfile + '")" 2>/dev/null; rm -f "' + pidfile + '"; fi'];
        inhibitProcStop.running = true;
    }

    Process {
        id: inhibitProcStart
        running: false
    }

    Process {
        id: inhibitProcStop
        running: false
    }

    Timer {
        id: refreshTimer
        interval: 350
        running: false
        repeat: false
        onTriggered: root.refresh()
    }

    Timer {
        interval: 8000
        running: !root.applying
        repeat: true
        onTriggered: root.refresh()
    }

    Timer {
        id: pollTimer
        interval: 5000
        running: root.popupOpen
        repeat: true
        onTriggered: root.refresh()
    }

    // ── Button ──────────────────────────────────────────────────────────────
    StyledRect {
        id: buttonBg
        variant: root.popupOpen ? "primary" : "bg"
        anchors.fill: parent
        enableShadow: root.layerEnabled

        topLeftRadius: root.vertical ? root.startRadius : root.startRadius
        topRightRadius: root.vertical ? root.startRadius : root.endRadius
        bottomLeftRadius: root.vertical ? root.endRadius : root.startRadius
        bottomRightRadius: root.vertical ? root.endRadius : root.endRadius

        Rectangle {
            anchors.fill: parent
            color: Styling.srItem("overprimary")
            opacity: root.popupOpen ? 0 : (root.isHovered ? 0.25 : 0)
            radius: parent.radius ?? 0

            Behavior on opacity {
                enabled: Config.animDuration > 0
                NumberAnimation {
                    duration: Config.animDuration / 2
                }
            }
        }

        // Mini monitor dibujado (evita depender de un glyph del font de iconos)
        Item {
            anchors.centerIn: parent
            width: 16
            height: 14

            Rectangle {
                width: parent.width
                height: 11
                radius: 2
                color: "transparent"
                border.width: 1.6
                border.color: root.popupOpen ? buttonBg.item : Styling.srItem("overprimary")
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
            }

            Rectangle {
                width: 5
                height: 3
                radius: 0.5
                color: root.popupOpen ? buttonBg.item : Styling.srItem("overprimary")
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.topMargin: 11
            }

            Rectangle {
                width: 10
                height: 1.5
                radius: 0.5
                color: root.popupOpen ? buttonBg.item : Styling.srItem("overprimary")
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.topMargin: 12.5
            }
        }

        MouseArea {
            anchors.fill: parent
            hoverEnabled: false
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                root.refresh();
                displayPopup.toggle();
            }
        }

        StyledToolTip {
            visible: root.isHovered && !root.popupOpen
            tooltipText: "Pantallas: " + root.modeLabel(root.detectMode())
        }
    }

    // ── Popup ───────────────────────────────────────────────────────────────
    BarPopup {
        id: displayPopup
        anchorItem: buttonBg
        bar: root.bar

        contentWidth: contentCol.implicitWidth + popupPadding * 2
        contentHeight: contentCol.implicitHeight + popupPadding * 2

        ColumnLayout {
            id: contentCol
            anchors.centerIn: parent
            spacing: 8

            // Título
            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Text {
                    text: "Pantallas"
                    font.family: Styling.defaultFont
                    font.pixelSize: Styling.fontSize(1)
                    font.bold: true
                    color: Styling.srItem("overprimary")
                    Layout.fillWidth: true
                }

                Text {
                    text: root.activeCount() === 1 ? "1 monitor"
                          : root.activeCount() + " monitores"
                    font.family: Styling.defaultFont
                    font.pixelSize: Styling.fontSize(-1)
                    color: Styling.srItem("overprimary")
                }
            }

            // Tiles de modo
            GridLayout {
                Layout.fillWidth: true
                columns: 2
                rowSpacing: 6
                columnSpacing: 6

                component ModeTile: StyledRect {
                    id: tile
                    required property string glyph
                    required property string labelText
                    required property string mvalue
                    required property bool msel
                    required property bool menabled

                    Layout.fillWidth: true
                    Layout.preferredWidth: 128
                    Layout.preferredHeight: 54

                    opacity: menabled ? 1 : 0.35
                    variant: msel ? "primary" : (tileMouse.containsMouse ? "focus" : "common")
                    enableShadow: false
                    radius: Styling.radius(0)

                    property bool buttonHovered: false

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        spacing: 8

                        Text {
                            text: tile.glyph
                            font.family: Styling.defaultFont
                            font.pixelSize: Styling.fontSize(2)
                            color: tile.item
                        }

                        Text {
                            Layout.fillWidth: true
                            text: tile.labelText
                            font.family: Styling.defaultFont
                            font.pixelSize: Styling.fontSize(0)
                            font.bold: true
                            color: tile.item
                            elide: Text.ElideRight
                            wrapMode: Text.WordWrap
                            maximumLineCount: 2
                        }
                    }

                    MouseArea {
                        id: tileMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        enabled: tile.menabled && !root.applying
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.applyMode(tile.mvalue)
                    }
                }

                ModeTile {
                    glyph: "◖"
                    labelText: "Solo portátil"
                    mvalue: "laptop"
                    msel: root.detectMode() === "laptop"
                    menabled: true
                }
                ModeTile {
                    glyph: "⧉"
                    labelText: "Duplicar"
                    mvalue: "mirror"
                    msel: root.detectMode() === "mirror"
                    menabled: root.extAvailable()
                }
                ModeTile {
                    glyph: "⇥"
                    labelText: "Extender"
                    mvalue: "extend"
                    msel: root.detectMode() === "extend"
                    menabled: root.extAvailable()
                }
                ModeTile {
                    glyph: "▨"
                    labelText: "Solo externo"
                    mvalue: "external"
                    msel: root.detectMode() === "external"
                    menabled: root.extAvailable()
                }
            }

            // Modo del externo + estado
            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                StyledRect {
                    id: extModeChip
                    visible: root.extAvailable()
                    variant: "common"
                    enableShadow: false
                    radius: Styling.radius(0)

                    Layout.preferredWidth: extModeRow.implicitWidth + 18
                    Layout.preferredHeight: 30

                    RowLayout {
                        id: extModeRow
                        anchors.centerIn: parent
                        spacing: 6

                        Text {
                            text: "▨"
                            font.family: Styling.defaultFont
                            font.pixelSize: Styling.fontSize(1)
                            color: extModeChip.item
                        }

                        Text {
                            id: extModeLabel
                            text: root.extChipLabel()
                            font.family: Styling.defaultFont
                            font.pixelSize: Styling.fontSize(0)
                            color: extModeChip.item
                            elide: Text.ElideMiddle
                        }
                    }

                    StyledToolTip {
                        visible: extModeMouse.containsMouse
                        tooltipText: "Resolución del HDMI. 'auto' usa la que prefiere la pantalla externa."
                    }

                    MouseArea {
                        id: extModeMouse
                        anchors.fill: parent
                        enabled: !root.applying
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.cycleExtMode()
                    }
                }

                Text {
                    Layout.fillWidth: true
                    text: root.statusText !== "" ? root.statusText
                          : (root.loaded
                              ? (root.extAvailable()
                                  ? "Modo: " + root.modeLabel(root.detectMode())
                                  : "Sin pantalla externa · " + root.modeLabel(root.detectMode()))
                              : "…")
                    font.family: Styling.defaultFont
                    font.pixelSize: Styling.fontSize(-1)
                    color: root.statusText === "Listo" ? Styling.srItem("overprimary")
                           : (root.statusText.indexOf("Error") === 0 ? Colors.error : Styling.srItem("overprimary"))
                    horizontalAlignment: Text.AlignRight
                    elide: Text.ElideRight
                }
            }
        }
    }
}