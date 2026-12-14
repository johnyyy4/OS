// felineOS dynamic island: a pill at the top center of every screen, on the bar.
// Shows the time and a few stats (felineos-island-stats); opens up when the
// mouse is over it: date, and each item with its name, details and a meter.
//
// What it shows: island.conf (see /usr/share/felineos/island/island.conf).
// Colors: the current felineOS theme (restarted by felineos-theme on a change).
// Started by felineos-island. Your own version of this file, if you want one:
// ~/.config/felineos/island/shell.qml (felineos-island uses it instead).
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland

ShellRoot {
    id: root

    property var items: []
    // Forest (the default theme) until the theme's colors are read.
    property var colors: ({
        base: "#13201a", surface: "#1c2e25", muted: "#35503f", text: "#e6f0e8",
        subtext: "#9fb5a6", accent: "#a8e07f", accent2: "#e6d48a", urgent: "#ff6b5c"
    })
    readonly property string font: "JetBrainsMono Nerd Font"

    // The data: one JSON line every 2 seconds.
    Process {
        id: stats
        running: true
        command: ["felineos-island-stats", Quickshell.env("FELINEOS_ISLAND_COLORS") || ""]
        stdout: SplitParser {
            onRead: line => {
                let msg
                try { msg = JSON.parse(line) } catch (e) { return }
                if (msg.colors && msg.colors.base) root.colors = msg.colors
                if (msg.items) root.items = msg.items
            }
        }
        // It should never stop; if it does (e.g. killed), start it again.
        onExited: restart.start()
    }
    Timer { id: restart; interval: 3000; onTriggered: stats.running = true }

    Variants {
        model: Quickshell.screens

        PanelWindow {
            id: win
            required property var modelData
            screen: modelData

            anchors.top: true
            // On the bar (Waybar: 8 px from the top, 34 px high), not below it.
            margins.top: 11
            exclusionMode: ExclusionMode.Ignore
            // Overlay: above Waybar (same Top layer would put it under the bar's
            // see-through background, whichever starts last). Overlay also stays
            // above fullscreen windows, so it hides itself during those (games).
            WlrLayershell.layer: WlrLayer.Overlay
            readonly property var workspace: Hyprland.monitorFor(modelData)?.activeWorkspace ?? null
            visible: !(workspace && workspace.hasFullscreen)
            WlrLayershell.namespace: "felineos-island"
            color: "transparent"
            // Room for the open island; only the pill itself takes clicks.
            implicitWidth: 460
            implicitHeight: 260
            mask: Region { item: pill }

            Rectangle {
                id: pill
                readonly property bool open: hover.containsMouse
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                width: open ? 420 : compact.implicitWidth + 28
                height: open ? details.implicitHeight + 28 : 28
                radius: open ? 22 : 14
                color: root.colors.base
                border.width: 2
                border.color: root.colors.accent
                clip: true

                Behavior on width  { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
                Behavior on height { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
                Behavior on radius { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }

                MouseArea {
                    id: hover
                    anchors.fill: parent
                    hoverEnabled: true
                }

                // Closed: one row, icon + value per item.
                Row {
                    id: compact
                    anchors.centerIn: parent
                    spacing: 14
                    opacity: pill.open ? 0 : 1
                    visible: opacity > 0
                    Behavior on opacity { NumberAnimation { duration: 150 } }

                    Repeater {
                        model: root.items
                        Row {
                            required property var modelData
                            readonly property bool isClock: modelData.id === "clock"
                            spacing: 5
                            Text {
                                visible: !parent.isClock
                                text: parent.modelData.icon
                                color: root.colors.accent
                                font.family: root.font
                                font.pixelSize: 14
                                anchors.verticalCenter: parent.verticalCenter
                            }
                            Text {
                                text: parent.modelData.text
                                color: parent.isClock ? root.colors.accent2 : root.colors.text
                                font.family: root.font
                                font.pixelSize: 13
                                font.bold: parent.isClock
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                    }
                }

                // Open: the time big, then one line per item.
                Column {
                    id: details
                    x: 22
                    y: 14
                    width: 420 - 44
                    spacing: 8
                    opacity: pill.open ? 1 : 0
                    visible: opacity > 0
                    Behavior on opacity { NumberAnimation { duration: 200 } }

                    Repeater {
                        model: root.items
                        Item {
                            required property var modelData
                            readonly property bool isClock: modelData.id === "clock"
                            width: details.width
                            height: isClock ? 40 : 22

                            // The clock: big time, date next to it.
                            Row {
                                visible: parent.isClock
                                spacing: 12
                                anchors.verticalCenter: parent.verticalCenter
                                Text {
                                    text: modelData.text
                                    color: root.colors.accent2
                                    font.family: root.font
                                    font.pixelSize: 26
                                    font.bold: true
                                }
                                Text {
                                    text: modelData.detail
                                    color: root.colors.subtext
                                    font.family: root.font
                                    font.pixelSize: 14
                                    anchors.baseline: parent.children[0].baseline
                                }
                            }

                            // Everything else: icon, name, value, meter.
                            Row {
                                visible: !parent.isClock
                                spacing: 10
                                anchors.verticalCenter: parent.verticalCenter
                                Text {
                                    width: 20
                                    text: modelData.icon
                                    color: root.colors.accent
                                    font.family: root.font
                                    font.pixelSize: 15
                                }
                                Text {
                                    width: 80
                                    text: modelData.label || ""
                                    color: root.colors.subtext
                                    font.family: root.font
                                    font.pixelSize: 13
                                    elide: Text.ElideRight
                                }
                                Text {
                                    width: modelData.level !== undefined ? 150 : 246
                                    text: modelData.detail || modelData.text
                                    color: root.colors.text
                                    font.family: root.font
                                    font.pixelSize: 13
                                    elide: Text.ElideRight
                                }
                                Rectangle {
                                    visible: modelData.level !== undefined
                                    width: 86
                                    height: 6
                                    radius: 3
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: root.colors.muted
                                    Rectangle {
                                        width: parent.width * Math.max(0, Math.min(1, modelData.level || 0))
                                        height: parent.height
                                        radius: 3
                                        color: (modelData.level || 0) > 0.85 ? root.colors.urgent : root.colors.accent
                                        Behavior on width { NumberAnimation { duration: 400 } }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
