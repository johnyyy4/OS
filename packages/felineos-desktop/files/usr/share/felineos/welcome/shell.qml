// felineOS welcome window: shortcuts, theme and wallpaper, gaming setup, updates
// and Undo. Opened by felineos-welcome (at the first login, from the app menu and
// Settings). Data: `felineos-welcome data`. Colors: the current felineOS theme.
// Your own version of this file: ~/.config/felineos/welcome/shell.qml.
import QtQuick
import Quickshell
import Quickshell.Io

ShellRoot {
    id: root
    settings.watchFiles: false

    Connections {
        target: Quickshell
        function onLastWindowClosed() { Qt.quit() }
    }

    // Forest (the default theme) until the theme's colors are read.
    property var c: ({
        base: "#13201a", surface: "#1c2e25", muted: "#35503f", text: "#e6f0e8",
        subtext: "#9fb5a6", accent: "#a8e07f", accent2: "#e6d48a", urgent: "#ff6b5c"
    })
    readonly property string font: "JetBrainsMono Nerd Font"

    property int page: 0
    readonly property var pages: [
        { icon: "󰌌", name: "Shortcuts" },
        { icon: "󰏘", name: "Look" },
        { icon: "󰊴", name: "Gaming" },
        { icon: "󰒃", name: "Safety & updates" }
    ]
    property var d: ({ themes: [], wallpapers: [], theme: "", wallpaper: "", steam: false, startup: false })
    property var power: ({ available: false, current: "", modes: [] })
    property string busy: ""       // what's being applied ("theme", "wallpaper", "power")
    property string failed: ""     // what couldn't be applied (the same words)
    property string copied: ""     // the launch option just copied

    function refresh() { dataProc.running = true; refreshPower() }
    // Asked again while it's being read (a mode was just set): once more after it.
    function refreshPower() {
        if (powerProc.running) { powerProc.again = true; return }
        powerProc.answered = false
        powerProc.running = true
    }
    // Run a felineOS command, then read everything again.
    function apply(what, cmd) {
        if (actProc.running) return
        busy = what
        failed = ""
        actProc.ok = false
        actProc.command = cmd
        actProc.running = true
    }
    function launch(cmd) { Quickshell.execDetached(cmd) }
    // A picture's path as a file:// URL: a "#", "?" or "%" in a file name
    // would end or garble a plain "file://" + path.
    function fileUrl(path) { return "file://" + path.split("/").map(encodeURIComponent).join("/") }
    // Wallpaper thumbnails load once the Look page is opened, not at startup.
    property bool lookSeen: false
    onPageChanged: { flick.contentY = 0; if (page === 1) lookSeen = true }

    // ---- data -----------------------------------------------------------------
    Process {
        id: dataProc
        running: true
        command: ["felineos-welcome", "data"]
        stdout: SplitParser { onRead: line => { try { root.d = JSON.parse(line) } catch (e) {} } }
    }
    Process {
        id: powerProc
        property bool again: false
        property bool answered: false
        running: true
        command: ["felineos-powermode", "status"]
        stdout: SplitParser { onRead: line => { try { root.power = JSON.parse(line); powerProc.answered = true } catch (e) {} } }
        onRunningChanged: {
            if (running) return
            if (again) { again = false; Qt.callLater(root.refreshPower) }
            else if (!answered) root.power = { available: false, failed: true, current: "", modes: [] }
        }
    }
    Process {
        id: actProc
        property bool ok: false
        onExited: code => ok = code === 0
        // (not onExited: that never comes when the command can't start at all)
        onRunningChanged: {
            if (running) return
            if (!ok) root.failed = root.busy
            root.busy = ""
            root.refresh()
        }
    }
    // Its own process: the switch works while a theme is being applied too.
    Process {
        id: startupProc
        property bool ok: false
        onExited: code => ok = code === 0
        onRunningChanged: {
            if (running) return
            root.failed = ok ? (root.failed === "startup" ? "" : root.failed) : "startup"
            if (!ok) dataProc.running = true   // the switch back to what it really is
        }
    }
    FileView {
        path: root.d.colors || ""
        watchChanges: true
        onFileChanged: reload()
        onLoaded: { try { const j = JSON.parse(text()); if (j.base) root.c = j } catch (e) {} }
    }
    Timer { id: copiedTimer; interval: 2000; onTriggered: root.copied = "" }

    // ---- the window -------------------------------------------------------------
    FloatingWindow {
        id: win
        title: "felineOS welcome"
        implicitWidth: 1060
        implicitHeight: 700
        color: root.c.base
        // Small screens (also big ones with a high scale): a slim sidebar, and no logo in it.
        readonly property bool narrow: width < 900
        readonly property bool low: height < 560
        readonly property bool tiny: narrow && height < 360   // the sidebar has room for icons only

        // sidebar
        Rectangle {
            id: side
            x: 14; y: 14
            width: win.narrow ? 96 : 240; height: parent.height - 28
            radius: 20
            color: root.c.surface

            Column {
                x: win.narrow ? 10 : 20; y: win.low ? 14 : 24
                spacing: 6
                Row {
                    visible: !win.low
                    x: win.narrow ? 16 : 0
                    spacing: 12
                    Rectangle {
                        width: 44; height: 44; radius: 22
                        color: root.c.accent
                        Txt { anchors.centerIn: parent; text: "󰏩"; color: root.c.base; font.pixelSize: 24 }
                    }
                    Column {
                        visible: !win.narrow
                        anchors.verticalCenter: parent.verticalCenter
                        Txt { text: "felineOS"; font.pixelSize: 19; font.bold: true }
                        Txt { text: "welcome"; color: root.c.subtext; font.pixelSize: 12 }
                    }
                }
                Item { visible: !win.low; width: 1; height: 22 }
                Repeater {
                    model: root.pages
                    Rectangle {
                        id: pageRow
                        required property var modelData
                        required property int index
                        readonly property bool isNow: index === root.page
                        width: win.narrow ? 76 : 200; height: win.tiny ? 24 : 40; radius: win.tiny ? 10 : 14
                        color: isNow ? root.c.accent : (pageHover.containsMouse ? root.c.muted : "transparent")
                        Behavior on color { ColorAnimation { duration: 150 } }
                        Grid {
                            x: win.narrow ? (parent.width - width) / 2 : 14
                            anchors.verticalCenter: parent.verticalCenter
                            columns: win.narrow ? 1 : 2   // slim: the name below the icon
                            spacing: win.narrow ? 0 : 12
                            verticalItemAlignment: Grid.AlignVCenter
                            horizontalItemAlignment: win.narrow ? Grid.AlignHCenter : Grid.AlignLeft
                            Txt { width: win.narrow ? undefined : 20; text: pageRow.modelData.icon; font.pixelSize: 17
                                  color: pageRow.isNow ? root.c.base : root.c.accent }
                            Txt { visible: !win.tiny; text: win.narrow ? pageRow.modelData.name.split(" ")[0] : pageRow.modelData.name
                                  font.pixelSize: win.narrow ? 10 : 14; font.bold: pageRow.isNow
                                  color: pageRow.isNow ? root.c.base : root.c.text }
                        }
                        MouseArea { id: pageHover; anchors.fill: parent; hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor; onClicked: root.page = pageRow.index }
                    }
                }
            }
            // Show at startup + close.
            Column {
                id: sideEnd
                readonly property int room: win.narrow ? 76 : 200
                x: win.narrow ? 10 : 20
                anchors.bottom: parent.bottom
                anchors.bottomMargin: win.narrow ? 10 : 20
                spacing: win.narrow ? 10 : 14
                Grid {
                    x: win.narrow ? (sideEnd.room - width) / 2 : 0
                    columns: win.narrow ? 1 : 2
                    spacing: win.narrow ? 4 : 10
                    verticalItemAlignment: Grid.AlignVCenter
                    horizontalItemAlignment: Grid.AlignHCenter
                    Rectangle {
                        width: 40; height: 22; radius: 11
                        color: root.d.startup ? root.c.accent : root.c.muted
                        Rectangle {
                            width: 16; height: 16; radius: 8; y: 3
                            x: root.d.startup ? 21 : 3
                            color: root.c.base
                            Behavior on x { NumberAnimation { duration: 150 } }
                        }
                        MouseArea {
                            anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (startupProc.running) return
                                const on = !root.d.startup
                                root.d = Object.assign({}, root.d, { startup: on })
                                startupProc.ok = false
                                startupProc.command = ["felineos-welcome", "startup", on ? "on" : "off"]
                                startupProc.running = true
                            }
                        }
                    }
                    Txt { text: win.narrow ? "Show at\nstartup" : "Show at startup"; color: root.c.subtext; font.pixelSize: win.narrow ? 10 : 12
                          horizontalAlignment: Text.AlignHCenter }
                }
                Failed { width: sideEnd.room; what: "startup"; text: win.narrow ? "Didn't work." : "Couldn't change \"Show at startup\"." }
                Label { visible: !win.narrow; width: 200; wrapMode: Text.Wrap; text: "Open this again any time: \"Welcome\" in the app menu (Super+Space) or in Settings." }
                Btn { width: sideEnd.room; icon: win.narrow ? "" : "󰄬"; label: "Let's go"; strong: true; onClicked: Qt.quit() }
            }
        }

        // page area
        Flickable {
            id: flick
            x: side.width + 14 + margin
            y: 28
            readonly property int margin: win.narrow ? 20 : 28
            width: parent.width - x - margin
            // (The "More below" line has its own place: a click too many on it mustn't
            // choose something on the page.)
            readonly property real room: parent.height - 42
            readonly property bool scrolls: contentHeight > room + 1
            height: scrolls ? room - more.height : room
            clip: true
            contentHeight: pageCol.implicitHeight + 14
            boundsBehavior: Flickable.StopAtBounds
            interactive: scrolls
            // (not back to the top: an error line that goes away makes the page shorter)
            onContentHeightChanged: contentY = Math.min(contentY, Math.max(0, contentHeight - height))

            // One page further (1) or back (-1), with a bit of the old one still in sight.
            function scrollBy(dir) {
                contentY = Math.max(0, Math.min(contentHeight - height, contentY + dir * Math.max(30, height - 30)))
            }

            Column {
                id: pageCol
                width: flick.width
                spacing: 16

                // ---- 0: shortcuts ----
                Column {
                    width: parent.width
                    spacing: 16
                    visible: root.page === 0
                    Title { text: "Welcome to felineOS =^.^=" }
                    Sub { text: "Everything is a few keys away. Super is the key with the Windows logo. You don't have to remember all of these: the app launcher and the panel (the power button at the top right) have buttons for the important ones." }
                    Grid {
                        width: parent.width
                        id: keys
                        columns: width < 620 ? 1 : 2
                        columnSpacing: 12
                        rowSpacing: 5
                        Repeater {
                            model: [
                                { k: ["Super", "Space"], t: "Apps (type to search)" },
                                { k: ["Super", "Enter"], t: "Terminal" },
                                { k: ["Super", "B"], t: "Firefox" },
                                { k: ["Super", "E"], t: "Files" },
                                { k: ["Super", "G"], t: "Steam" },
                                { k: ["Super", "I"], t: "Settings" },
                                { k: ["Super", "Q"], t: "Close the window" },
                                { k: ["Super", "V"], t: "Float / tile the window" },
                                { k: ["Super", "F"], t: "Fullscreen on / off" },
                                { k: ["Super", "1…0"], t: "Go to workspace 1 to 10" },
                                { k: ["Super", "Shift", "1…0"], t: "Move the window there" },
                                { k: ["Super", "Arrows"], t: "Focus the window next to it" },
                                { k: ["Super", "Drag"], t: "Move (right button: resize)" },
                                { k: ["Super", "S"], t: "Scratchpad (hidden workspace)" },
                                { k: ["Print"], t: "Screenshot of an area" },
                                { k: ["Shift", "Print"], t: "Screenshot of the whole screen" },
                                { k: ["Super", "Shift", "Print"], t: "Screenshot of a window" },
                                { k: ["Super", "L"], t: "Lock the screen" },
                                { k: ["Super", "Shift", "E"], t: "Power menu" },
                                { k: ["Alt", "Shift"], t: "Next keyboard layout" }
                            ]
                            Rectangle {
                                required property var modelData
                                width: (keys.width - 12 * (keys.columns - 1)) / keys.columns
                                height: 36; radius: 12
                                color: root.c.surface
                                Row {
                                    id: keyRow
                                    x: 12
                                    width: parent.width - 24
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 5
                                    Repeater {
                                        model: modelData.k
                                        Rectangle {
                                            required property string modelData
                                            width: keyTxt.implicitWidth + 14; height: 26; radius: 7
                                            anchors.verticalCenter: parent.verticalCenter
                                            color: root.c.base
                                            border.width: 1; border.color: root.c.muted
                                            Txt { id: keyTxt; anchors.centerIn: parent; text: parent.modelData; font.pixelSize: 11; font.bold: true; color: root.c.accent }
                                        }
                                    }
                                    Item { width: 6; height: 1 }
                                    Txt { anchors.verticalCenter: parent.verticalCenter; text: modelData.t; font.pixelSize: 12
                                          width: Math.max(40, keyRow.width - x); wrapMode: Text.Wrap; maximumLineCount: 2; elide: Text.ElideRight }
                                }
                            }
                        }
                    }
                    Sub { text: "Screenshots are saved in Pictures/Screenshots and copied, ready to paste: click the notification to open one. Super+J splits tiled windows the other way. Three fingers left/right on a touchpad switch workspaces. Point at the island at the top of the screen for CPU, GPU, RAM and temperatures." }
                    // (says it in the sidebar when that's wide enough)
                    Sub { visible: win.narrow; text: "Open this again any time: \"Welcome\" in the app menu (Super+Space) or in Settings." }
                }

                // ---- 1: look ----
                Column {
                    width: parent.width
                    spacing: 16
                    visible: root.page === 1
                    Title { text: "Make it yours" }
                    Sub { text: "Pick a color theme: the bar, menus, notifications, terminal, lock screen and window borders all change at once. Change it later in Settings → Colors." }
                    Flow {
                        width: parent.width
                        spacing: 10
                        Repeater {
                            model: root.d.themes || []
                            ThemeCard {
                                required property var modelData
                                name: modelData.name
                                current: root.d.theme === modelData.name
                                bg: modelData.base; fg: modelData.text; a1: modelData.accent; a2: modelData.accent2
                                onPicked: root.apply("theme", modelData.id === "forest" ? ["felineos-theme", "reset"] : ["felineos-theme", "set", modelData.id])
                            }
                        }
                        ThemeCard {
                            name: "From wallpaper"
                            icon: "󰸉"
                            current: root.d.theme === "Wallpaper"
                            onPicked: root.apply("theme", ["felineos-theme", "from-wallpaper"])
                        }
                        ThemeCard {
                            name: "Pick a color"
                            icon: "󰴱"
                            current: (root.d.theme || "").indexOf("Custom #") === 0
                            again: true   // another color, while one is in use
                            onPicked: root.apply("theme", ["felineos-theme"])
                        }
                    }
                    Label { visible: root.busy === "theme"; text: "󰔟  Applying…" }
                    Failed { what: "theme"; text: "Couldn't change the colors. Try again, or pick another theme." }

                    Item { width: 1; height: 4 }
                    Txt { text: "Wallpaper"; font.pixelSize: 17; font.bold: true }
                    Sub { text: "felineOS wallpapers and the pictures in your Pictures folder (and Pictures/Wallpapers). More with \"Choose a file…\" or Settings → Wallpaper." }
                    Flow {
                        width: parent.width
                        spacing: 10
                        Repeater {
                            model: root.d.wallpapers || []
                            Rectangle {
                                id: wp
                                required property string modelData
                                readonly property bool current: root.d.wallpaper === modelData
                                width: 200; height: 124; radius: 14
                                color: root.c.surface
                                border.width: current ? 3 : (wpHover.containsMouse ? 2 : 0)
                                border.color: current ? root.c.accent : root.c.muted
                                Image {
                                    anchors.fill: parent; anchors.margins: 6
                                    source: root.lookSeen ? root.fileUrl(wp.modelData) : ""
                                    sourceSize.width: 400
                                    fillMode: Image.PreserveAspectCrop
                                    asynchronous: true
                                    smooth: true
                                }
                                Rectangle {
                                    visible: wp.current
                                    anchors.right: parent.right; anchors.top: parent.top; anchors.margins: 12
                                    width: 26; height: 26; radius: 13; color: root.c.accent
                                    Txt { anchors.centerIn: parent; text: "󰄬"; color: root.c.base; font.pixelSize: 15 }
                                }
                                MouseArea {
                                    id: wpHover
                                    anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                    onClicked: if (!wp.current) root.apply("wallpaper", ["felineos-wallpaper", "set", wp.modelData])
                                }
                            }
                        }
                        Rectangle {
                            width: 200; height: 124; radius: 14
                            color: "transparent"
                            border.width: 1; border.color: root.c.muted
                            Column {
                                anchors.centerIn: parent
                                spacing: 6
                                Txt { anchors.horizontalCenter: parent.horizontalCenter; text: "󰉋"; color: root.c.accent; font.pixelSize: 26 }
                                Txt { anchors.horizontalCenter: parent.horizontalCenter; text: "Choose a file…"; font.pixelSize: 13 }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                        onClicked: root.apply("wallpaper", ["felineos-wallpaper"]) }
                        }
                    }
                    Label { visible: root.busy === "wallpaper"; text: "󰔟  Applying…" }
                    Failed { what: "wallpaper"; text: "Couldn't change the wallpaper. Try again, or pick another picture (PNG, JPEG or WebP)." }
                }

                // ---- 2: gaming ----
                Column {
                    width: parent.width
                    spacing: 16
                    visible: root.page === 2
                    Title { text: "Ready to play" }
                    Sub { text: "Steam, Proton (Windows games on Linux), GameMode and MangoHud come with felineOS, with the graphics drivers for AMD and Intel." }
                    Card {
                        width: parent.width
                        Column {
                            width: parent.width
                            spacing: 10
                            Txt { text: "󰓓  1. Open Steam and log in"; font.pixelSize: 15; font.bold: true }
                            Sub { text: root.d.steam ? "Super+G opens it too. The first start downloads Steam's own files: give it a minute."
                                                     : "Steam isn't installed. In a terminal (Super+Enter): sudo pacman -S felineos-gaming" }
                            Btn { visible: root.d.steam; icon: "󰓓"; label: "Open Steam"; strong: true; onClicked: root.launch(["steam"]) }
                        }
                    }
                    Card {
                        width: parent.width
                        Column {
                            width: parent.width
                            spacing: 10
                            Txt { text: "󰍹  2. Turn on Proton for all games"; font.pixelSize: 15; font.bold: true }
                            Sub { text: "In Steam: Steam (top left) → Settings → Compatibility → turn on \"Enable Steam Play for all other titles\", then restart Steam. Now every Windows game can be installed. How well a game runs: protondb.com" }
                            Btn { icon: "󰖟"; label: "Open ProtonDB"; onClicked: root.launch(["xdg-open", "https://www.protondb.com"]) }
                        }
                    }
                    Card {
                        width: parent.width
                        Column {
                            width: parent.width
                            spacing: 10
                            Txt { text: "󰆏  3. Launch options (optional)"; font.pixelSize: 15; font.bold: true }
                            Sub { text: "Right-click a game → Properties → Launch options, and paste one of these:" }
                            Repeater {
                                model: [
                                    { opt: "gamemoderun %command%", what: "GameMode: CPU at full speed while you play" },
                                    { opt: "mangohud %command%", what: "MangoHud: FPS and temperatures on screen (Right Shift+F12 hides it)" },
                                    { opt: "gamemoderun mangohud %command%", what: "Both" }
                                ]
                                Rectangle {
                                    required property var modelData
                                    width: parent.width
                                    height: optCol.implicitHeight + 18; radius: 12
                                    color: root.c.base
                                    Column {
                                        id: optCol
                                        x: 14
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: parent.width - 140
                                        spacing: 2
                                        Txt { width: parent.width; wrapMode: Text.Wrap; text: modelData.opt; font.pixelSize: 13; font.bold: true; color: root.c.accent2 }
                                        Label { width: parent.width; wrapMode: Text.Wrap; text: modelData.what }
                                    }
                                    Btn {
                                        anchors.right: parent.right; anchors.rightMargin: 8
                                        anchors.verticalCenter: parent.verticalCenter
                                        height: 36; width: 110
                                        icon: root.copied === modelData.opt ? "󰄬" : "󰆏"
                                        label: root.copied === modelData.opt ? "Copied" : "Copy"
                                        onClicked: { root.launch(["wl-copy", "--", modelData.opt]); root.copied = modelData.opt; copiedTimer.restart() }
                                    }
                                }
                            }
                        }
                    }
                    Card {
                        width: parent.width
                        Column {
                            width: parent.width
                            spacing: 10
                            Txt { text: "󰓅  4. Power mode for games"; font.pixelSize: 15; font.bold: true }
                            Sub { text: "Performance+ runs the PC at full speed and turns off blur, shadows and animations for a few more FPS. Back to Balanced for everyday use. Also in the panel (power button, top right), where \"Auto\" switches to Performance by itself while a game runs (Proton games and some native Linux games)." }
                            Flow {
                                width: parent.width
                                spacing: 8
                                visible: root.power.available
                                Repeater {
                                    model: root.power.modes || []
                                    Btn {
                                        required property string modelData
                                        readonly property var names: ({ "power-saver": "Saver", "balanced": "Balanced",
                                                                       "performance": "Performance", "performance-plus": "Performance+" })
                                        label: names[modelData] || modelData
                                        strong: root.power.current === modelData
                                        enabled: root.busy === ""
                                        // (the active mode too: picked by hand, it stays
                                        // after a game that auto switched it for)
                                        onClicked: root.apply("power", ["felineos-powermode", "set", modelData])
                                    }
                                }
                            }
                            Label {
                                visible: !root.power.available
                                width: parent.width; wrapMode: Text.Wrap
                                text: root.power.failed ? "Couldn't read the power mode."
                                                        : "Power modes aren't available (power-profiles-daemon isn't running)."
                            }
                            Failed { what: "power"; text: "Couldn't change the power mode." }
                        }
                    }
                }

                // ---- 3: safety & updates ----
                Column {
                    width: parent.width
                    spacing: 16
                    visible: root.page === 3
                    Title { text: "Safe updates" }
                    Sub { text: "felineOS is based on Arch Linux: you get new versions of everything all the time. A few habits keep it smooth." }
                    Card {
                        width: parent.width
                        Column {
                            width: parent.width
                            spacing: 10
                            Txt { text: "󰮯  Update every week or two"; font.pixelSize: 15; font.bold: true }
                            Sub { text: "The pacman icon in the bar shows how many updates are waiting; click it to update everything. Before updating, it shows Arch Linux's news, and stops to ask when an update needs a step by hand." }
                            Flow {
                                width: parent.width
                                spacing: 8
                                Btn { icon: "󰚰"; label: "Update now"; strong: true; onClicked: root.launch(["felineos-update"]) }
                                Btn { icon: "󰎕"; label: "Arch Linux news"; onClicked: root.launch(["xdg-open", "https://archlinux.org/news/"]) }
                            }
                        }
                    }
                    Card {
                        width: parent.width
                        Column {
                            width: parent.width
                            spacing: 10
                            Txt { text: "󰕌  Undo an update"; font.pixelSize: 15; font.bold: true }
                            Sub { text: "Before every update and every program you install or remove, felineOS saves a snapshot of the system. Something broke? Undo puts the system back the way it was (your files stay), then restart. Also in the panel and in Settings." }
                            Sub { text: "The computer doesn't start any more? In the boot menu, pick \"felineOS snapshots\" and start an older one, then use Undo there to keep it." }
                            Btn { icon: "󰕌"; label: "Undo an update…"; onClicked: root.launch(["felineos-rollback"]) }
                        }
                    }
                    Card {
                        width: parent.width
                        Column {
                            width: parent.width
                            spacing: 10
                            Txt { text: "󰒃  Firewall"; font.pixelSize: 15; font.bold: true }
                            Sub { text: "Connections from outside are blocked, except Steam's local network features (Remote Play, game transfers) from your own network. See it in a terminal: sudo ufw status" }
                        }
                    }
                }
            }
        }
        // Says that the page goes on; a click scrolls.
        Item {
            id: more
            visible: flick.contentHeight - flick.height - flick.contentY > 4
            x: flick.x; y: flick.y + flick.height
            width: flick.width; height: 30
            Txt { anchors.centerIn: parent; text: "󰅀  More below"; color: root.c.accent; font.pixelSize: 12 }
            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                        onClicked: flick.scrollBy(1) }
        }
        // The same by keyboard (keys that no text field and no list here uses).
        Shortcut { sequences: ["PgDown"]; onActivated: flick.scrollBy(1) }
        Shortcut { sequences: ["PgUp"]; onActivated: flick.scrollBy(-1) }
    }

    // ---- building blocks ------------------------------------------------------------
    component Txt: Text { color: root.c.text; font.family: root.font }
    component Title: Txt { font.pixelSize: 26; font.bold: true }
    component Sub: Txt { width: parent ? parent.width : 400; wrapMode: Text.Wrap; color: root.c.subtext; font.pixelSize: 13 }
    component Label: Txt { color: root.c.subtext; font.pixelSize: 12 }
    // An error line, shown when `what` couldn't be applied (until the next try).
    component Failed: Label {
        property string what
        visible: root.failed === what
        width: parent ? parent.width : 400
        wrapMode: Text.Wrap
        color: root.c.urgent
    }

    component Card: Rectangle {
        id: card
        property int padding: 16
        default property alias content: inner.data
        implicitHeight: inner.childrenRect.height + 2 * padding
        radius: 16
        color: root.c.surface
        Item {
            id: inner
            x: card.padding; y: card.padding
            width: card.width - 2 * card.padding
            height: card.height - 2 * card.padding
        }
    }

    component Btn: Rectangle {
        id: btn
        property string icon
        property string label
        property bool strong: false
        property bool enabled: true
        signal clicked()
        implicitWidth: btnRow.implicitWidth + 32
        height: 42; radius: 14
        opacity: enabled ? 1 : 0.4
        color: strong ? root.c.accent : (btnHover.containsMouse && enabled ? root.c.muted : "transparent")
        border.width: strong ? 0 : 1
        border.color: root.c.muted
        Behavior on color { ColorAnimation { duration: 150 } }
        Row {
            id: btnRow
            anchors.centerIn: parent
            spacing: 8
            Txt { visible: btn.icon !== ""; text: btn.icon; font.pixelSize: 15; color: btn.strong ? root.c.base : root.c.accent; anchors.verticalCenter: parent.verticalCenter }
            Txt { text: btn.label; font.pixelSize: 14; font.bold: btn.strong; color: btn.strong ? root.c.base : root.c.text; anchors.verticalCenter: parent.verticalCenter }
        }
        MouseArea { id: btnHover; anchors.fill: parent; hoverEnabled: true; cursorShape: btn.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: if (btn.enabled) btn.clicked() }
    }

    // A theme: its colors as a little preview (or an icon), its name.
    component ThemeCard: Rectangle {
        id: tc
        property string name
        property string icon: ""
        property bool current: false
        property bool again: false     // can be picked while it's the current one
        property color bg: root.c.base
        property color fg: root.c.text
        property color a1: root.c.accent
        property color a2: root.c.accent2
        signal picked()
        width: 138; height: 112; radius: 14
        color: root.c.surface
        border.width: current ? 3 : (tcHover.containsMouse ? 2 : 0)
        border.color: current ? root.c.accent : root.c.muted
        Rectangle {
            x: 10; y: 10
            width: parent.width - 20; height: 56; radius: 10
            color: tc.bg
            border.width: 1; border.color: Qt.rgba(1, 1, 1, 0.08)
            Row {
                visible: tc.icon === ""
                anchors.centerIn: parent
                spacing: 8
                Rectangle { width: 22; height: 22; radius: 11; color: tc.a1 }
                Rectangle { width: 22; height: 22; radius: 11; color: tc.a2 }
                Rectangle { width: 22; height: 22; radius: 11; color: tc.fg }
            }
            Txt { visible: tc.icon !== ""; anchors.centerIn: parent; text: tc.icon; color: root.c.accent; font.pixelSize: 26 }
        }
        Txt {
            anchors.horizontalCenter: parent.horizontalCenter
            y: 76
            width: parent.width - 16
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            text: (tc.current ? "󰄬 " : "") + tc.name
            font.pixelSize: 13
            font.bold: tc.current
        }
        MouseArea { id: tcHover; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                    onClicked: if ((!tc.current || tc.again) && root.busy === "") tc.picked() }
    }
}
