-- Ambxst
loadfile(os.getenv("HOME") .. "/.local/share/ambxst/hyprland.lua")()

-- OVERRIDES
-- Down here you can write or source anything that you want to override from Ambxst's settings.

-- Monitores: los gestiona el mod HDMI (display.sh / watchdog).
-- No dejar hl.monitor fijos aquí: al recargar Hyprland reaplicaban Extender,
-- reactivaban la eDP y forzaban scale=1 en el HDMI (interfaz enorme).

hl.config({
    input = {
        kb_layout = "us",
        kb_variant = "intl",

        touchpad = {
            natural_scroll = true,
        },
    },
})

-- EX-SELECTOR HDMI (retirado 2026-09-13): se reemplaza por un mod nativo de
-- Ambxst. Nota para el futuro mod: en este Dell, Fn+F8 emite F8 o XF86Display
-- según el estado del bloq Fn (ver CONCEPTO.md en
-- ~/.config/quickshell/display-menu-archived/).

-- Guardián de pantallas: si un apply deja todo apagado o se va el HDMI en
-- Solo externo, vuelve a encender la eDP. Se arranca con Hyprland.
hl.on("hyprland.start", function()
    hl.exec_cmd(os.getenv("HOME") .. "/.config/quickshell/display-menu/display-guard.sh")
end)

-- Emergencia: recuperar pantalla interna si un cambio deja todo negro.
hl.bind("SUPER + ALT + F10", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.config/quickshell/display-menu/display.sh recover"), { locked = true })
