// felineOS panel: slides out from the top right (the power button in the bar).
// This PC's info, felineOS updates, the power mode, quick access, power buttons.
//
// Started hidden by felineos-panel at login; `felineos-panel` opens/closes it
// (IPC target "panel": open, close, toggle). Escape or a click elsewhere closes it.
// Data: `felineos-panel info|updates`, `felineos-powermode status|set|auto`.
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
    property var power: ({ available: false, current: "", modes: [], auto: false, boosted: false, game: null })
    property string pendingMode: ""     // a mode being switched to
    property bool modeFailed: false     // the last click on a mode or Auto didn't work
    property string confirm: ""         // power button waiting for a second click
    onConfirmChanged: if (confirm) confirmTimer.restart()
    Timer { id: confirmTimer; interval: 4000; onTriggered: root.confirm = "" }

    function show() {
        // Open on the monitor that has the focus.
        const name = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : ""
        for (const s of Quickshell.screens)
            if (s.name === name) win.screen = s
        confirm = ""
        modeFailed = false
        scroller.contentY = 0
        open = true
        infoProc.running = true
        refreshPower()
        refreshUpdates()
    }
    function hide() { open = false; confirm = "" }
    // fresh: check now (the refresh button); otherwise the last check, shared
    // with the bar's update button, is used when it's recent (felineos-update list).
    function refreshUpdates(fresh) {
        if (updatesProc.running) return
        checking = true
        updatesProc.fresh = !!fresh
        updatesProc.answered = false
        updatesProc.running = true
    }
    // One reading at a time; asked again meanwhile (a mode was just set), the
    // running one may be out of date: read once more after it.
    function refreshPower() {
        if (powerProc.running) { powerProc.again = true; return }
        powerProc.answered = false
        powerProc.running = true
    }
    // The mode may change while the panel is open (a game opens or closes).
    Timer {
        interval: 5000
        repeat: true
        running: root.open
        onTriggered: if (!powerProc.running && !setProc.running && !autoProc.running) root.refreshPower()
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
        property bool answered: false
        command: ["felineos-panel", "updates"].concat(fresh ? ["--fresh"] : [])
        stdout: SplitParser { onRead: line => { try { root.updates = JSON.parse(line); updatesProc.answered = true } catch (e) {} } }
        // (not onExited: that never comes when the command can't start at all)
        onRunningChanged: {
            if (running) return
            root.checking = false
            // No answer: the last one may not be true any more.
            if (!answered)
                root.updates = {
                    state: "failed", count: 0,
                    packages: (root.updates.packages || []).map(p => ({ name: p.name, version: p.version, update: "" }))
                }
        }
    }
    Process {
        id: powerProc
        property bool again: false
        property bool answered: false
        property string last: ""
        command: ["felineos-powermode", "status"]
        // (only a change is taken over: new values rebuild the mode buttons,
        // which would drop a click being made)
        stdout: SplitParser {
            onRead: line => {
                try {
                    if (line !== powerProc.last) root.power = JSON.parse(line)
                    powerProc.last = line
                    powerProc.answered = true
                } catch (e) {}
            }
        }
        onRunningChanged: {
            if (running) return
            if (again) { again = false; Qt.callLater(root.refreshPower); return }
            if (!answered) {
                last = ""
                root.power = { available: false, failed: true, current: "", modes: [], auto: false, boosted: false, game: null }
            }
            if (!setProc.running) root.pendingMode = ""
        }
    }
    Process {
        id: setProc
        property string mode: ""
        command: ["felineos-powermode", "set", mode]
        property bool ok: false
        onExited: code => ok = code === 0
        onRunningChanged: {
            if (running) { ok = false; root.modeFailed = false; return }
            root.modeFailed = !ok
            root.refreshPower()
        }
    }
    Process {
        id: autoProc
        property bool on: false
        command: ["felineos-powermode", "auto", on ? "on" : "off"]
        property bool ok: false
        onExited: code => ok = code === 0
        onRunningChanged: {
            if (running) { ok = false; root.modeFailed = false; return }
            root.modeFailed = !ok
            root.refreshPower()
        }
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
        // Never taller than the screen (a 1280x800 screen, a long update
        // list): the card scrolls instead, above the power buttons.
        readonly property real maxHeight: screen ? screen.height - margins.top - 8 : 100000
        implicitHeight: Math.min(card.implicitHeight + 24, maxHeight)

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
            implicitHeight: content.implicitHeight + 12 + footer.implicitHeight + 32
            height: Math.min(implicitHeight, win.maxHeight - 24)
            radius: 22
            color: root.colors.base
            border.width: 2
            border.color: root.colors.accent
            opacity: win.shown
            transform: Translate { y: (1 - win.shown) * -18 }

            focus: true
            Keys.onEscapePressed: root.hide()

            Flickable {
                id: scroller
                x: 16
                y: 16
                width: card.width - 32
                height: Math.max(0, card.height - 32 - 12 - footer.implicitHeight)
                contentHeight: content.implicitHeight
                interactive: contentHeight > height
                boundsBehavior: Flickable.StopAtBounds
                clip: true

                Column {
                    id: content
                    width: scroller.width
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
                            // (the notification with the reason is behind the panel)
                            if (root.modeFailed) return "That didn't work: close the panel to see why"
                            if (root.power.failed) return "Couldn't read the power mode"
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
                                            // (the active mode too: picked by hand, it stays
                                            // after a game that auto switched it for)
                                            if (setProc.running) return
                                            root.pendingMode = modeBtn.modelData
                                            setProc.mode = modeBtn.modelData
                                            setProc.running = true
                                        }
                                    }
                                }
                            }
                        }
                        // Auto: Performance while a game runs (opt-in, felineos-powermode auto).
                        // Without a performance mode it can only be turned off.
                        Row {
                            id: autoRow
                            readonly property bool usable: (root.power.modes || []).indexOf("performance") >= 0
                            width: parent.width
                            spacing: 10
                            visible: root.power.available
                            Rectangle {
                                id: autoSwitch
                                readonly property bool canClick: autoRow.usable || on
                                opacity: canClick ? 1 : 0.45
                                readonly property bool on: autoProc.running ? autoProc.on : !!root.power.auto
                                anchors.verticalCenter: parent.verticalCenter
                                width: 36; height: 20; radius: 10
                                color: on ? root.colors.accent : root.colors.muted
                                Behavior on color { ColorAnimation { duration: 150 } }
                                Rectangle {
                                    width: 14; height: 14; radius: 7; y: 3
                                    x: autoSwitch.on ? 19 : 3
                                    color: root.colors.base
                                    Behavior on x { NumberAnimation { duration: 150 } }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: autoSwitch.canClick ? Qt.PointingHandCursor : Qt.ArrowCursor
                                    onClicked: {
                                        root.confirm = ""
                                        if (!autoSwitch.canClick || autoProc.running || setProc.running) return
                                        autoProc.on = !root.power.auto
                                        autoProc.running = true
                                    }
                                }
                            }
                            Column {
                                width: parent.width - autoSwitch.width - 10
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 1
                                Text {
                                    width: parent.width
                                    text: "Auto: Performance while a game runs"
                                    color: root.colors.text
                                    font.family: root.font
                                    font.pixelSize: 11
                                    elide: Text.ElideRight
                                }
                                Text {
                                    width: parent.width
                                    text: {
                                        if (!autoRow.usable) return "This PC has no Performance mode"
                                        if (!root.power.boosted) return "For Proton games and some native Linux games"
                                        if (root.power.game === false) return "Not switched back after the game yet: you can pick a mode above"
                                        return (root.power.game ? "A game is running" : "Switched for a game")
                                            + ": switches back when it closes. Click Perf to keep it"
                                    }
                                    color: root.power.boosted ? root.colors.accent2 : root.colors.subtext
                                    font.family: root.font
                                    font.pixelSize: 10
                                    wrapMode: Text.Wrap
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
                            if (u.state === "failed") return "Couldn't check for updates"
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
                                { icon: "󰀻", label: "Apps",       cmd: ["felineos-menu"] },
                                { icon: "󰒓", label: "Settings",   cmd: ["felineos-settings"] },
                                { icon: "󰸉", label: "Wallpaper",  cmd: ["felineos-wallpaper"] },
                                { icon: "󰏘", label: "Colors",     cmd: ["felineos-theme"] },
                                { icon: "󰍹", label: "Displays",   cmd: ["nwg-displays"] },
                                { icon: "󰖩", label: "Wi-Fi",      cmd: ["felineos-wifi"] },
                                { icon: "󰹑", label: "Screenshot", cmd: ["felineos-screenshot", "area"] },
                                { icon: "󰃤", label: "Report",     cmd: ["felineos-report"] },
                                { icon: "󱠡", label: "Welcome",    cmd: ["felineos-welcome"] }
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
                }
            }

            // ---- power buttons ----
            // Not scrolled: the bar's power button opens the panel, so they're
            // always in view, also on a small screen.
            Column {
                id: footer
                x: 16
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 16
                width: card.width - 32
                spacing: 12

                Rectangle {
                    width: parent.width
                    height: 1
                    color: root.colors.muted
                }
                Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: 10
                    Repeater {
                        // felineos-power, not systemctl or hyprctl: it shows a message
                        // when it's refused (an update is being installed).
                        model: [
                            { id: "lock",     icon: "󰌾", name: "Lock",      cmd: ["felineos-lock"],                    ask: false },
                            { id: "suspend",  icon: "󰤄", name: "Suspend",   cmd: ["felineos-power", "suspend"],        ask: false },
                            { id: "logout",   icon: "󰍃", name: "Log out",   cmd: ["felineos-power", "logout"],         ask: true },
                            { id: "reboot",   icon: "󰜉", name: "Reboot",    cmd: ["felineos-power", "reboot"],         ask: true },
                            { id: "poweroff", icon: "󰐥", name: "Shut down", cmd: ["felineos-power", "poweroff"],       ask: true }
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

            // Where the scrolled view is, when it has to scroll.
            Rectangle {
                visible: scroller.interactive
                x: card.width - 10
                y: scroller.y + scroller.visibleArea.yPosition * scroller.height
                width: 4
                height: scroller.visibleArea.heightRatio * scroller.height
                radius: 2
                color: root.colors.muted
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
