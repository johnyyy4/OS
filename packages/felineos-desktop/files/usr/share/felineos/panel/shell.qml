// felineOS panel: slides out from the top right (the power button in the bar).
// This PC's info, felineOS updates, the power mode, quick access, power buttons.
//
// Started hidden by felineos-panel at login; `felineos-panel` opens/closes it
// (IPC target "panel": open, close, toggle). Escape or a click elsewhere closes it.
// Data: `felineos-panel info|updates`, `felineos-powermode status|set`.
// Colors: the current felineOS theme (island/colors.json), reloaded on change.
// Your own version of this file: ~/.config/felineos/panel/shell.qml.
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland

ShellRoot {
    id: root

    property bool open: false
    // Forest (the default theme) until the theme's colors are read.
    property var colors: ({
        base: "#13201a", surface: "#1c2e25", muted: "#35503f", text: "#e6f0e8",
        subtext: "#9fb5a6", accent: "#a8e07f", accent2: "#e6d48a", urgent: "#ff6b5c"
    })
    readonly property string font: "JetBrainsMono Nerd Font"

    property var info: ({})
    property var updates: ({})
    property bool checking: false
    property var power: ({ available: false, current: "", modes: [] })
    property string pendingMode: ""     // a mode being switched to
    property string confirm: ""         // power button waiting for a second click
    onConfirmChanged: if (confirm) confirmTimer.restart()
    Timer { id: confirmTimer; interval: 4000; onTriggered: root.confirm = "" }

    function show() {
        // Open on the monitor that has the focus.
        const name = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : ""
        for (const s of Quickshell.screens)
            if (s.name === name) win.screen = s
        confirm = ""
        open = true
        infoProc.running = true
        powerProc.running = true
        refreshUpdates()
    }
    function hide() { open = false; confirm = "" }
    // fresh: check now (the refresh button); otherwise the last check, shared
    // with the bar's update button, is used when it's recent (felineos-update list).
    function refreshUpdates(fresh) {
        if (updatesProc.running) return
        checking = true
        updatesProc.fresh = !!fresh
        updatesProc.running = true
    }
    function run(cmd) { hide(); Quickshell.execDetached(cmd) }

    IpcHandler {
        target: "panel"
        function open(): void { root.show() }
        function close(): void { root.hide() }
        function toggle(): void { if (root.open) root.hide(); else root.show() }
    }

    // ---- data ---------------------------------------------------------------

    FileView {
        id: colorFile
        path: Quickshell.env("FELINEOS_PANEL_COLORS") || ""
        watchChanges: true
        onFileChanged: reload()
        onLoaded: {
            try {
                const c = JSON.parse(text())
                if (c.base) root.colors = c
            } catch (e) {}
        }
    }

    Process {
        id: infoProc
        command: ["felineos-panel", "info"]
        stdout: SplitParser { onRead: line => { try { root.info = JSON.parse(line) } catch (e) {} } }
    }
    Process {
        id: updatesProc
        property bool fresh: false
        command: ["felineos-panel", "updates"].concat(fresh ? ["--fresh"] : [])
        stdout: SplitParser { onRead: line => { try { root.updates = JSON.parse(line) } catch (e) {} } }
        onExited: root.checking = false
    }
    Process {
        id: powerProc
        command: ["felineos-powermode", "status"]
        stdout: SplitParser { onRead: line => { try { root.power = JSON.parse(line) } catch (e) {} } }
    }
    Process {
        id: setProc
        property string mode: ""
        command: ["felineos-powermode", "set", mode]
        onExited: { root.pendingMode = ""; powerProc.running = true }
    }

    // ---- the window -----------------------------------------------------------

    PanelWindow {
        id: win
        anchors.top: true
        anchors.right: true
        // Just under the bar (Waybar: 8 px from the top, 34 px high).
        margins.top: 48
        margins.right: 8
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "felineos-panel"
        WlrLayershell.keyboardFocus: root.open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
        color: "transparent"
        implicitWidth: 392
        implicitHeight: card.implicitHeight + 24

        // 0 = hidden, 1 = open; animated both ways.
        property real shown: root.open ? 1 : 0
        Behavior on shown { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        visible: shown > 0

        HyprlandFocusGrab {
            windows: [win]
            active: root.open
            onCleared: root.hide()
        }

        Rectangle {
            id: card
            width: 380
            x: 4
            implicitHeight: content.implicitHeight + 32
            height: implicitHeight
            radius: 22
            color: root.colors.base
            border.width: 2
            border.color: root.colors.accent
            opacity: win.shown
            transform: Translate { y: (1 - win.shown) * -18 }

            focus: true
            Keys.onEscapePressed: root.hide()

            Column {
                id: content
                x: 16
                y: 16
                width: card.width - 32
                spacing: 12

                // ---- who and what ----
                Row {
                    width: parent.width
                    spacing: 12
                    Rectangle {
                        width: 46; height: 46; radius: 23
                        color: root.colors.accent
                        Text {
                            anchors.centerIn: parent
                            text: "󰏩"
                            color: root.colors.base
                            font.family: root.font
                            font.pixelSize: 24
                        }
                    }
                    Column {
                        width: parent.width - 46 - 12 - uptimeChip.width - 12
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 2
                        Text {
                            width: parent.width
                            text: root.info.user || ""
                            color: root.colors.text
                            font.family: root.font
                            font.pixelSize: 17
                            font.bold: true
                            elide: Text.ElideRight
                        }
                        Text {
                            width: parent.width
                            text: (root.info.user || "") + "@" + (root.info.host || "")
                            color: root.colors.subtext
                            font.family: root.font
                            font.pixelSize: 12
                            elide: Text.ElideRight
                        }
                    }
                    Rectangle {
                        id: uptimeChip
                        anchors.verticalCenter: parent.verticalCenter
                        width: uptimeText.implicitWidth + 18
                        height: 24
                        radius: 12
                        color: root.colors.surface
                        Text {
                            id: uptimeText
                            anchors.centerIn: parent
                            text: "󰔟 " + (root.info.uptime || "")
                            color: root.colors.subtext
                            font.family: root.font
                            font.pixelSize: 12
                        }
                    }
                }

                // System lines.
                Column {
                    width: parent.width
                    spacing: 3
                    Repeater {
                        model: [
                            { label: "System", value: root.info.os },
                            { label: "Kernel", value: root.info.kernel },
                            { label: "CPU",    value: root.info.cpu },
                            { label: "GPU",    value: root.info.gpu }
                        ]
                        Row {
                            required property var modelData
                            visible: !!modelData.value
                            spacing: 8
                            Text {
                                width: 62
                                text: modelData.label
                                color: root.colors.subtext
                                font.family: root.font
                                font.pixelSize: 12
                            }
                            Text {
                                width: content.width - 70
                                text: modelData.value || ""
                                color: root.colors.text
                                font.family: root.font
                                font.pixelSize: 12
                                elide: Text.ElideRight
                            }
                        }
                    }
                }

                // ---- power mode ----
                Section {
                    title: "Power mode"
                    note: {
                        const m = root.pendingMode || root.power.current
                        if (!root.power.available) return "Not available (power-profiles-daemon is off)"
                        if (m === "power-saver") return "Longer battery, slower"
                        if (m === "balanced") return "Everyday use"
                        if (m === "performance") return "Full speed for games"
                        if (m === "performance-plus") return "Full speed + light desktop: no blur, shadows or animations"
                        return ""
                    }
                    Row {
                        id: modeRow
                        width: parent.width
                        spacing: 6
                        Repeater {
                            model: root.power.modes || []
                            Rectangle {
                                id: modeBtn
                                required property string modelData
                                readonly property bool active: (root.pendingMode || root.power.current) === modelData
                                readonly property var look: ({
                                    "power-saver":      { icon: "󰌪", name: "Saver" },
                                    "balanced":         { icon: "󰗑", name: "Balanced" },
                                    "performance":      { icon: "󰓅", name: "Perf" },
                                    "performance-plus": { icon: "󰊴", name: "Perf+" }
                                })[modelData] || { icon: "", name: modelData }
                                width: (modeRow.width - 6 * ((root.power.modes || []).length - 1)) / Math.max(1, (root.power.modes || []).length)
                                height: 50
                                radius: 14
                                color: active ? root.colors.accent : (modeHover.containsMouse ? root.colors.muted : root.colors.surface)
                                Behavior on color { ColorAnimation { duration: 150 } }
                                Column {
                                    anchors.centerIn: parent
                                    spacing: 2
                                    Text {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: modeBtn.look.icon
                                        color: modeBtn.active ? root.colors.base : root.colors.accent
                                        font.family: root.font
                                        font.pixelSize: 18
                                    }
                                    Text {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: modeBtn.look.name
                                        color: modeBtn.active ? root.colors.base : root.colors.text
                                        font.family: root.font
                                        font.pixelSize: 11
                                        font.bold: modeBtn.active
                                    }
                                }
                                MouseArea {
                                    id: modeHover
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.confirm = ""
                                        if (modeBtn.active || setProc.running) return
                                        root.pendingMode = modeBtn.modelData
                                        setProc.mode = modeBtn.modelData
                                        setProc.running = true
                                    }
                                }
                            }
                        }
                    }
                }

                // ---- updates ----
                Section {
                    title: "felineOS updates"
                    note: {
                        const u = root.updates
                        if (u.state === "live") return "Live USB: install felineOS to get updates"
                        if (root.checking && !u.state) return "Checking…"
                        if (u.state === "pending") return u.count + (u.count === 1 ? " update" : " updates") + " waiting"
                        if (u.state === "uptodate") return "Everything is up to date"
                        if (u.state === "offline") return "Couldn't check (offline?)"
                        return root.checking ? "Checking…" : ""
                    }
                    Column {
                        id: pkgList
                        width: parent.width
                        spacing: 4
                        visible: (root.updates.packages || []).length > 0
                        Repeater {
                            model: root.updates.packages || []
                            Row {
                                required property var modelData
                                spacing: 8
                                Text {
                                    text: "󰏗"
                                    color: root.colors.accent
                                    font.family: root.font
                                    font.pixelSize: 13
                                }
                                Text {
                                    width: 150
                                    text: modelData.name
                                    color: root.colors.text
                                    font.family: root.font
                                    font.pixelSize: 12
                                    elide: Text.ElideRight
                                }
                                Text {
                                    width: pkgList.width - 150 - 13 - 16
                                    horizontalAlignment: Text.AlignRight
                                    text: modelData.update ? modelData.version + " → " + modelData.update : modelData.version
                                    color: modelData.update ? root.colors.accent2 : root.colors.subtext
                                    font.family: root.font
                                    font.pixelSize: 12
                                    elide: Text.ElideLeft
                                }
                            }
                        }
                    }
                    Row {
                        width: parent.width
                        spacing: 6
                        Button {
                            width: parent.width - 46 - 92 - 12
                            icon: "󰚰"
                            label: root.updates.state === "pending" ? "Update now" : "Update"
                            strong: root.updates.state === "pending"
                            enabled: root.updates.state !== "live"
                            onClicked: root.run(["felineos-update"])
                        }
                        // Put the system back the way it was before an update (felineos-rollback).
                        Button {
                            width: 92
                            icon: "󰕌"
                            label: "Undo"
                            enabled: root.updates.state !== "live"
                            onClicked: root.run(["felineos-rollback"])
                        }
                        Button {
                            width: 46
                            icon: root.checking ? "󰔟" : "󰑐"
                            enabled: !root.checking && root.updates.state !== "live"
                            onClicked: root.refreshUpdates(true)
                        }
                    }
                }

                // ---- quick access ----
                Grid {
                    width: parent.width
                    columns: 3
                    spacing: 6
                    Repeater {
                        model: [
                            { icon: "󰀻", label: "Apps",      cmd: ["felineos-menu"] },
                            { icon: "󰒓", label: "Settings",  cmd: ["felineos-settings"] },
                            { icon: "󰸉", label: "Wallpaper", cmd: ["felineos-wallpaper"] },
                            { icon: "󰏘", label: "Colors",    cmd: ["felineos-theme"] },
                            { icon: "󰍹", label: "Displays",  cmd: ["nwg-displays"] },
                            { icon: "󰖩", label: "Wi-Fi",     cmd: ["felineos-wifi"] }
                        ]
                        Button {
                            required property var modelData
                            width: (content.width - 12) / 3
                            icon: modelData.icon
                            label: modelData.label
                            onClicked: root.run(modelData.cmd)
                        }
                    }
                }

                // ---- power buttons ----
                Rectangle {
                    width: parent.width
                    height: 1
                    color: root.colors.muted
                }
                Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: 10
                    Repeater {
                        model: [
                            { id: "lock",     icon: "󰌾", name: "Lock",      cmd: ["felineos-lock"],                    ask: false },
                            { id: "suspend",  icon: "󰤄", name: "Suspend",   cmd: ["systemctl", "suspend"],             ask: false },
                            { id: "logout",   icon: "󰍃", name: "Log out",   cmd: ["hyprctl", "dispatch", "hl.dsp.exit()"], ask: true },
                            { id: "reboot",   icon: "󰜉", name: "Reboot",    cmd: ["systemctl", "reboot"],              ask: true },
                            { id: "poweroff", icon: "󰐥", name: "Shut down", cmd: ["systemctl", "poweroff"],            ask: true }
                        ]
                        Rectangle {
                            id: pwr
                            required property var modelData
                            readonly property bool asking: root.confirm === modelData.id
                            width: 56; height: 40; radius: 20
                            color: asking ? root.colors.urgent : (pwrHover.containsMouse ? root.colors.muted : root.colors.surface)
                            Behavior on color { ColorAnimation { duration: 150 } }
                            Text {
                                anchors.centerIn: parent
                                text: pwr.modelData.icon
                                color: pwr.asking ? root.colors.base : (pwr.modelData.id === "poweroff" ? root.colors.urgent : root.colors.text)
                                font.family: root.font
                                font.pixelSize: 18
                            }
                            MouseArea {
                                id: pwrHover
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (pwr.modelData.ask && !pwr.asking) { root.confirm = pwr.modelData.id; return }
                                    root.run(pwr.modelData.cmd)
                                }
                            }
                        }
                    }
                }
                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: {
                        if (root.confirm === "logout") return "Click again to log out"
                        if (root.confirm === "reboot") return "Click again to reboot"
                        if (root.confirm === "poweroff") return "Click again to shut down"
                        return "=^.^="
                    }
                    color: root.confirm ? root.colors.urgent : root.colors.muted
                    font.family: root.font
                    font.pixelSize: 11
                }
            }
        }
    }

    // ---- small building blocks -----------------------------------------------

    // A titled box with a one-line note; children go below.
    component Section: Rectangle {
        id: sec
        property string title
        property string note
        default property alias body: inner.data
        width: content.width
        implicitHeight: col.implicitHeight + 24
        radius: 16
        color: root.colors.surface
        Column {
            id: col
            x: 12; y: 12
            width: parent.width - 24
            spacing: 8
            Column {
                width: parent.width
                spacing: 2
                Text {
                    text: sec.title
                    color: root.colors.text
                    font.family: root.font
                    font.pixelSize: 13
                    font.bold: true
                }
                Text {
                    width: parent.width
                    visible: text !== ""
                    text: sec.note
                    color: root.colors.subtext
                    font.family: root.font
                    font.pixelSize: 11
                    wrapMode: Text.Wrap
                }
            }
            Column {
                id: inner
                width: parent.width
                spacing: 8
            }
        }
    }

    // A rounded button: icon, optional label; `strong` = filled with the accent.
    component Button: Rectangle {
        id: btn
        property string icon
        property string label
        property bool strong: false
        property bool enabled: true
        signal clicked()
        height: 38
        radius: 12
        opacity: enabled ? 1 : 0.45
        color: strong ? root.colors.accent : (btnHover.containsMouse && enabled ? root.colors.muted : root.colors.base)
        border.width: strong ? 0 : 1
        border.color: root.colors.muted
        Behavior on color { ColorAnimation { duration: 150 } }
        Row {
            anchors.centerIn: parent
            spacing: 6
            Text {
                text: btn.icon
                color: btn.strong ? root.colors.base : root.colors.accent
                font.family: root.font
                font.pixelSize: 15
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                visible: btn.label !== ""
                text: btn.label
                color: btn.strong ? root.colors.base : root.colors.text
                font.family: root.font
                font.pixelSize: 12
                font.bold: btn.strong
                anchors.verticalCenter: parent.verticalCenter
            }
        }
        MouseArea {
            id: btnHover
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: btn.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: if (btn.enabled) btn.clicked()
        }
    }
}
