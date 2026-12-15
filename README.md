# Monitor Tool Mod para Ambxst

Selector de pantallas para Hyprland/Ambxst con modos **Solo portátil**, **Duplicar**, **Extender** y **Solo externo**, además de tapa segura, recuperación automática y escala de interfaz adaptada al monitor.

## Contenido

- `ambxst-mod/`: paquete del mod `aron.hdmi-display` para Ambxst.
  - `payload/modules/bar/DisplaySelectorButton.qml`
  - `patches/bar-content.patch`
  - `ambxst.mod.json`, `settings.json`
- `scripts/`: lógica y UI externa que usa el mod.
  - `display.sh`
  - `display-lid-watchdog.sh`
  - `display-guard.sh`
  - `lid-policy.sh`
  - `qs-refresh.sh`
  - `shell.qml`
- `patches/ambxst-integration.patch`: cambios necesarios en el código de Ambxst (guardas `null`, `IdleInhibitor`, `IdleService` en solo externo, `GlobalStates` e import de `CompactPlayer`).
- `docs/selector-de-pantallas-hdmi.txt`: documentación técnica completa.
- `examples/`: configuración de ejemplo para Hyprland y binds de tapa.

## Características

- `Solo externo` enciende y verifica el HDMI antes de apagar la eDP; si falla, mantiene/restaura la pantalla interna.
- `display-guard.sh` revisa cada 2 s: si no queda ningún monitor activo o desaparece el HDMI en Solo externo con la eDP apagada, vuelve a encender la eDP.
- Atajo de emergencia: `SUPER+ALT+F10` ejecuta `display.sh recover`.
- Tapa: `lid-policy.sh` no bloquea/apaga nada en Solo externo; en los demás modos mantiene bloqueo/DPMS.
- Escala automática por tamaño físico: `scale_ext = scale_int × ppi_ext / ppi_int`, con mínimo `0.75` y conservando la escala interna de la laptop.
- Watchdog mantiene layout, posición y escala tras recargas de Ambxst.
- `qs-refresh.sh` no lanza Quickshell si Hyprland ya terminó.

## Instalación

1. Copiar los scripts a la ruta que espera el QML:

   ```sh
   mkdir -p ~/.config/quickshell/display-menu
   cp scripts/* ~/.config/quickshell/display-menu/
   chmod +x ~/.config/quickshell/display-menu/*.sh
   ```

2. Copiar el paquete del mod:

   ```sh
   mkdir -p ~/.local/share/ambxst/mods/packages
   cp -a ambxst-mod ~/.local/share/ambxst/mods/packages/aron.hdmi-display
   ```

3. Aplicar el parche de integración de Ambxst (en `~/.local/src/ambxst` y en la generación activa):

   ```sh
   git -C ~/.local/src/ambxst apply /ruta/a/patches/ambxst-integration.patch
   ```

   Si hay una generación activa en `~/.local/share/ambxst/mods/generations/...`, aplicar los mismos cambios ahí o reconstruir los mods desde Ambxst.

4. Usar `examples/hyprland.lua` como override (sin reglas `hl.monitor` fijas, con el guardián y el atajo `SUPER+ALT+F10`). Ajustar las rutas si el usuario no es `aron`.

5. Configurar los binds de tapa con `examples/lid-binds.json` o dejar los que ya tengas, apuntando a `lid-policy.sh`.

6. Recargar:

   ```sh
   ambxst reload
   ```

## Nota importante de hardware

El Dell Inspiron 15 3530 tiene HDMI 1.4 con máximo documentado de `1920x1080@60`. El monitor Xiaomi pide `3440x1440@100` por EDID; Hyprland solo expone 1080p por ese HDMI. Para 100 Hz reales hace falta DisplayPort o USB-C con DisplayPort Alt Mode. El mod adapta la escala de la interfaz a la resolución disponible, pero no puede superar el límite del puerto.

## Documentación

Ver `docs/selector-de-pantallas-hdmi.txt` (incluye historial, causa raíz, límites y pruebas).
