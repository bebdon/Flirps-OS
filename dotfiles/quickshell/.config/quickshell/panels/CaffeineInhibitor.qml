import QtQuick
import Quickshell
import Quickshell.Wayland

// Keeps the screen awake while Caffeine is on: an idle inhibitor on its own invisible 1px
// window. hypridle keeps running, so locking by hand and before sleep still work.
// The window is rebuilt on another screen if the one it is on goes away.
Variants {
    model: Caffeine.on && Quickshell.screens.length > 0 ? [Quickshell.screens[0]] : []

    PanelWindow {
        id: win
        required property var modelData
        property int frames: 0
        readonly property bool settled: frames >= 5

        screen: modelData
        color: "transparent"
        anchors { top: true; left: true }
        implicitWidth: 1
        implicitHeight: 1
        exclusiveZone: 0
        WlrLayershell.layer: WlrLayer.Overlay       // Hyprland hides the top layer under fullscreen apps
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        WlrLayershell.namespace: "qs-caffeine"
        mask: Region {}                 // never steals clicks

        // Hyprland ignores an inhibitor whose window isn't mapped yet or is still at opacity 0,
        // and doesn't look again when it appears. So draw a few frames first.
        Item { id: probe }
        Connections {
            target: probe.Window.window
            enabled: !win.settled
            function onFrameSwapped() {
                win.frames++;
                if (!win.settled) probe.Window.window.update();
            }
        }
        IdleInhibitor { window: win; enabled: win.settled }
    }
}
