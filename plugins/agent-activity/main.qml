pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtCore
import Quickshell
import Quickshell.Wayland
import Caelestia.Config
import qs.components
import qs.services

// Desktop activity indicator for the NOCA computer-controller.
//
// When an agent drives the desktop with mouse or keyboard, this shows it:
// a glowing ring at the agent's last pointer target, a frame around the
// screen it is working on, and an "agent working" pill. The data comes from
// the controller's /activity feed on this machine - one small request per
// tick, nothing else is contacted and nothing is written.
//
// The glow sits on the cursor while the agent acts: the agent moves the
// cursor to its target before acting, so the ring marks where the work is
// happening without needing to track the live cursor.
Scope {
    id: root

    // Plugin settings. The shell's Plugins page writes the first two
    // properties (in manifest order), so they are read fresh.
    Settings {
        id: store

        property string controllerUrl: ""
        property string token: ""

        category: "Plugin_agent-activity"
    }

    AgentSource {
        id: source

        controllerUrl: store.controllerUrl
        token: store.token
    }

    // ---- Where the indicator lives ----------------------------------------

    // The display containing the agent's last pointer target. The controller
    // reports the target in desktop pixels together with the per-display
    // bounds in that same space, so the display is found by containment and
    // needs no guessing. Keyboard-only work carries no target, so it stays
    // on the last display the agent pointed at.
    readonly property var targetDisplay: {
        const point = source.lastPoint;
        if (point === null)
            return null;
        const displays = source.displays;
        for (const display of displays) {
            const bounds = display.bounds;
            if (bounds === undefined)
                continue;
            if (point.x >= bounds.x && point.x < bounds.x + bounds.width
                    && point.y >= bounds.y && point.y < bounds.y + bounds.height)
                return display;
        }
        return null;
    }

    // The screen the overlay window follows. The display is matched to a
    // screen by name; when the names do not line up, the canvas origin from
    // the feed maps the target into the screens' own space. Before any
    // pointer work (or with no mapping at all) it is the first screen.
    readonly property var targetScreen: {
        const screens = Quickshell.screens;
        const display = root.targetDisplay;
        if (display !== null) {
            for (const screen of screens) {
                if (screen.name === display.id)
                    return screen;
            }
        }
        const point = source.lastPoint;
        if (point !== null && source.canvasOrigin !== null) {
            const gx = point.x - source.canvasOrigin.x;
            const gy = point.y - source.canvasOrigin.y;
            for (const screen of screens) {
                if (gx >= screen.x && gx < screen.x + screen.width
                        && gy >= screen.y && gy < screen.y + screen.height)
                    return screen;
            }
        }
        return screens.length > 0 ? screens[0] : null;
    }

    // ---- Visibility: on with activity, fading out after -------------------

    property bool showing: false

    Connections {
        target: source

        function onActiveChanged(): void {
            if (source.active) {
                root.showing = true;
                fadeTimer.stop();
            } else {
                fadeTimer.restart();
            }
        }
    }

    Timer {
        id: fadeTimer
        interval: 1200
        repeat: false
        onTriggered: root.showing = false
    }

    // ---- The overlay window -----------------------------------------------

    PanelWindow {
        id: win

        screen: root.targetScreen
        WlrLayershell.namespace: "agent-activity"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.exclusionMode: ExclusionMode.Ignore
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        color: "transparent"
        visible: root.showing

        // No input region: the overlay never takes clicks or keys away from
        // the desktop underneath it (the NotifData/IdleInhibitor pattern).
        mask: Region {}

        anchors.top: true
        anchors.bottom: true
        anchors.left: true
        anchors.right: true

        // Frame around the screen the agent is working on.
        Rectangle {
            id: frame

            anchors.fill: parent
            anchors.margins: 10
            radius: 12
            color: "transparent"
            border.width: 5
            border.color: Colours.palette.m3primary
            opacity: root.showing ? 1 : 0

            Behavior on opacity {
                NumberAnimation {
                    duration: 300
                }
            }
        }

        // Glow ring at the agent's last pointer target. It fades in while
        // the agent is active and away again shortly after.
        Rectangle {
            id: glow

            readonly property real localX: {
                const point = source.lastPoint;
                if (point === null)
                    return -9999;
                const display = root.targetDisplay;
                if (display !== null && display.bounds !== undefined)
                    return point.x - display.bounds.x;
                if (source.canvasOrigin !== null && win.screen !== null)
                    return point.x - source.canvasOrigin.x - win.screen.x;
                return -9999;
            }
            readonly property real localY: {
                const point = source.lastPoint;
                if (point === null)
                    return -9999;
                const display = root.targetDisplay;
                if (display !== null && display.bounds !== undefined)
                    return point.y - display.bounds.y;
                if (source.canvasOrigin !== null && win.screen !== null)
                    return point.y - source.canvasOrigin.y - win.screen.y;
                return -9999;
            }

            x: localX - width / 2
            y: localY - height / 2
            width: 64
            height: 64
            radius: width / 2
            color: Qt.alpha(Colours.palette.m3primary, 0.12)
            border.width: 3
            border.color: Colours.palette.m3primary
            opacity: source.active ? 1 : 0

            Behavior on opacity {
                NumberAnimation {
                    duration: source.active ? 150 : 900
                }
            }

            // Gentle pulse while the agent is active.
            SequentialAnimation on scale {
                running: source.active
                loops: Animation.Infinite
                NumberAnimation {
                    to: 1.12
                    duration: 450
                    easing.type: Easing.InOutQuad
                }
                NumberAnimation {
                    to: 1.0
                    duration: 450
                    easing.type: Easing.InOutQuad
                }
            }
        }

        // The label, inside the frame at the top of the screen.
        Rectangle {
            id: pill

            anchors.top: parent.top
            anchors.topMargin: 26
            anchors.horizontalCenter: parent.horizontalCenter
            implicitWidth: row.implicitWidth + 28
            implicitHeight: row.implicitHeight + 14
            radius: height / 2
            color: Colours.palette.m3surfaceContainerHigh
            border.width: 1
            border.color: Colours.palette.m3outlineVariant
            opacity: root.showing ? 1 : 0

            Behavior on opacity {
                NumberAnimation {
                    duration: 300
                }
            }

            RowLayout {
                id: row

                anchors.centerIn: parent
                spacing: 8

                MaterialIcon {
                    text: "touch_app"
                    color: Colours.palette.m3primary
                    fontStyle: Tokens.font.title.small
                }

                StyledText {
                    text: qsTr("agent working")
                    font: Tokens.font.label.large
                    color: Colours.palette.m3onSurface
                }
            }
        }
    }
}
