// felineOS graphical installer (started by felineos-install-gui on the live USB).
//
// A window that asks the same questions as the text installer and then runs
// `felineos-install run` (as root, through sudo) with the answers; that script
// does all the real work and checks every answer again before touching a disk.
//   probe     -> what this PC has (disks, boot mode, internet, guesses)
//   layouts   -> keyboard layouts
//   checkpkgs -> are the extra packages real (advanced mode)
// Beginner mode shows "What does this mean?" help on every step; advanced mode
// is compact and adds the partition size and extra packages.
import QtQuick
import Quickshell
import Quickshell.Io

ShellRoot {
    id: root
    settings.watchFiles: false   // no reload (it would reset every answer)

    // Closing the window ends the installer.
    Connections {
        target: Quickshell
        function onLastWindowClosed() { Qt.quit() }
    }

    // ---- look ----------------------------------------------------------------
    property var c: ({   // Forest, unless the live session's theme file says otherwise
        base: "#13201a", surface: "#1c2e25", muted: "#35503f", text: "#e6f0e8",
        subtext: "#9fb5a6", accent: "#a8e07f", accent2: "#e6d48a", urgent: "#ff6b5c"
    })
    readonly property string font: "JetBrainsMono Nerd Font"

    // ---- state -----------------------------------------------------------------
    property int step: 0
    readonly property var steps: [
        { icon: "󰏩", name: "Welcome" },
        { icon: "󰖩", name: "Internet" },
        { icon: "󰌌", name: "Keyboard" },
        { icon: "󰋊", name: "Disk" },
        { icon: "󰀄", name: "Account" },
        { icon: "󰺲", name: "Summary" },
        { icon: "󰇚", name: "Install" }
    ]
    property bool beginner: true
    property bool modeChosen: false

    property var pc: null              // probe result
    property bool probing: true
    property bool online: false
    property bool checkingNet: false
    property var layouts: []
    property var timezones: []

    // answers
    property string mode: ""           // erase | alongside
    property string disk: ""
    // The id of the disk the user actually clicked (from that probe). The backend
    // refuses to touch DISK if it's another drive by now, even with the same name.
    property string diskId: ""
    property int sizeGib: 0            // alongside, advanced: 0 = all free space
    property string kb: "us"
    property string kbVariant: ""
    property string kbName: "English (US)"
    property string kb2: ""
    property bool kbTouched: false     // the user picked a layout: guesses don't change it any more
    property bool retypePassword: false
    property string tz: ""
    property string fullname: ""
    property string username: ""
    property bool usernameEdited: false
    property string hostname: "felineos"
    property string password: ""
    property string password2: ""
    property bool alongConfirmed: false
    property string extraPkgs: ""
    property bool noGaming: false
    property var pkgCheck: null        // {ok, missing, error} for extraPkgs as checked
    property string pkgChecked: ""

    // install
    property int percent: 0
    property string status: ""
    property string logText: ""
    property bool showLog: false
    property string error: ""
    property var done: null
    property bool installing: false

    readonly property var diskInfo: {
        if (!pc) return null
        for (const d of pc.disks) if (d.name === disk) return d
        return null
    }

    function gib(bytes) { return Math.round(bytes / 1073741824) }
    function size(bytes) {
        const g = bytes / 1073741824
        return g >= 1000 ? (g / 1024).toFixed(1) + " TB" : (g >= 10 ? Math.round(g) : g.toFixed(1)) + " GB"
    }
    // What's on a disk, in a word or two (for the disk buttons).
    function diskContents(d) {
        if (d.unread) return "can't be read"
        if (!d.parts.length) return "empty"
        const has = t => d.parts.some(p => p.fstype === t)
        if (has("ntfs") || has("BitLocker")) return "Windows"
        if (d.parts.some(p => p.label === "felineOS")) return "felineOS"
        if (["btrfs", "ext4", "xfs", "f2fs", "crypto_LUKS", "LVM2_member"].some(has)) return "Linux"
        return d.parts.length + (d.parts.length === 1 ? " partition" : " partitions")
    }
    // The system(s) felineOS goes next to, for the texts. NTFS counts as Windows: then the
    // advice for Windows is shown, also if it's only a data partition.
    readonly property bool nextToWindows: !!diskInfo && diskInfo.parts.some(p => p.fstype === "ntfs" || p.fstype === "BitLocker")
    readonly property bool nextToLinux: !!diskInfo && diskInfo.parts.some(p => ["btrfs", "ext4", "xfs", "f2fs", "crypto_LUKS", "LVM2_member"].includes(p.fstype))
    readonly property string other: nextToWindows && nextToLinux ? "Windows and Linux" : nextToWindows ? "Windows" : nextToLinux ? "your other Linux" : "your other system"
    function nl(s) { return (s || "").replace(/\\n/g, "\n") }

    function usernameProblem() {
        if (!username) return "Pick a user name."
        if (!/^[a-z_][a-z0-9_-]{0,31}$/.test(username)) return "Lowercase letters, digits, - and _ only, starting with a letter."
        if (["root", "bin", "daemon", "mail", "ftp", "http", "nobody", "dbus", "greeter", "git", "gamemode",
             "games", "users", "video", "audio", "input", "wheel", "adm", "sys", "log", "uucp", "kvm"].indexOf(username) >= 0)
            return "The system uses this name itself. Pick another one."
        return ""
    }
    function hostnameProblem() {
        return /^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$/.test(hostname) ? "" : "Letters, digits and - only."
    }
    function passwordProblem() {
        if (!password) return "Pick a password."
        if (password !== password2) return "The two passwords don't match."
        return ""
    }
    function extrasReady() {
        const want = extraPkgs.trim()
        return want === "" || (pkgCheck && pkgCheck.ok && pkgChecked === want)
    }

    function canNext() {
        switch (step) {
        case 0: return !probing && pc !== null && modeChosen
        case 1: return online
        case 2: return kb !== ""
        case 3:
            if (!diskInfo || !mode) return false
            if (mode === "erase") return diskInfo.erase_problem === ""
            return diskInfo.alongside_problem === "" && alongConfirmed
        case 4: return !usernameProblem() && !hostnameProblem() && !passwordProblem()
        case 5: return tz !== "" && extrasReady()
        }
        return false
    }

    // Erasing a disk takes two clicks, so one stray click can't wipe it.
    property bool armed: false
    Timer { id: armTimer; interval: 4000; onTriggered: root.armed = false }
    onStepChanged: {
        armed = false
        // From the keyboard step on, this session types with the chosen layout: the
        // password typed later must be the one the installed system expects.
        if (step === 2) applyKeyboard()
    }
    onModeChanged: armed = false

    function next() {
        if (step === 5 && mode === "erase" && !armed) { armed = true; armTimer.restart(); return }
        if (step === 5) { startInstall(); return }
        step = Math.min(step + 1, 6)
    }
    function back() { if (step > 0 && !installing) step-- }

    function setKeyboard(l, v, name) {
        kb = l; kbVariant = v; kbName = name; kbTouched = true
        // A layout without Latin letters gets English (US) next to it (user names are Latin).
        if (!kb2 && pc && pc.nonlatin && pc.nonlatin.indexOf(l) >= 0) kb2 = "us"
        if (kb2 === kb) kb2 = ""
        applyKeyboard()
    }
    function setKeyboard2(l) {
        kb2 = l; kbTouched = true
        applyKeyboard()
    }
    function nameOf(l) {
        for (const x of layouts) if (x.layout === l && !x.variant) return x.name
        return l
    }
    // Same layout in this live session, so the "Try it" box (and everything else) types with it.
    property string appliedKeyboard: ""
    function applyKeyboard() {
        const lay = kb2 ? kb + "," + kb2 : kb
        const vari = kb2 ? kbVariant + "," : kbVariant
        const opts = kb2 ? "grp:alt_shift_toggle" : ""
        const key = lay + "|" + vari + "|" + opts
        if (key === appliedKeyboard) return
        const changed = appliedKeyboard !== ""
        appliedKeyboard = key
        Quickshell.execDetached(["hyprctl", "eval",
            'hl.config({ input = { kb_layout = "' + lay + '", kb_variant = "' + vari + '", kb_options = "' + opts + '" } })'])
        // A password typed with the old layout might not be the same keys any more.
        if (changed && (password || password2)) {
            pw1.text = ""; pw2.text = ""; password = ""; password2 = ""
            retypePassword = true
        }
    }

    function startInstall() {
        step = 6
        installing = true
        error = ""; done = null; percent = 0; status = "Starting"; logText = ""
        installProc.running = true
    }
    function answers() {
        const a = [
            "MODE=" + mode, "DISK=" + disk, "DISK_ID=" + diskId, "KB=" + kb, "KB_VARIANT=" + kbVariant, "KB2=" + kb2,
            "TZ=" + tz, "HOSTNAME=" + hostname, "USERNAME=" + username,
            "FULLNAME=" + fullname.replace(/\n/g, " "), "PASSWORD=" + password,
            "EXTRA_PKGS=" + (beginner ? "" : extraPkgs.trim()),
            "NO_GAMING=" + (!beginner && noGaming ? "yes" : "no")
        ]
        if (mode === "alongside" && !beginner && sizeGib > 0) a.push("SIZE_GIB=" + sizeGib)
        return a.join("\n") + "\nEND\n"
    }

    // ---- processes ---------------------------------------------------------------
    FileView {
        path: Quickshell.env("FELINEOS_INSTALLER_COLORS") || ""
        onLoaded: { try { const j = JSON.parse(text()); if (j.base && j.base.indexOf("{") < 0) root.c = j } catch (e) {} }
    }

    Process {
        id: probeProc
        running: true
        command: ["sudo", "-n", "/usr/local/bin/felineos-install", "probe"]
        stdout: SplitParser {
            onRead: line => {
                if (line[0] !== "{") return
                try {
                    const p = JSON.parse(line)
                    root.pc = p
                    root.online = p.internet
                    if (!root.tz) root.tz = p.tz_guess || ""
                    // Guess the keyboard from the location (only until the user picks one).
                    if (root.layouts.length) root.guessKeyboard()
                    // One disk: pick it.
                    if (p.disks.length === 1 && !root.disk) { root.disk = p.disks[0].name; root.diskId = p.disks[0].id }
                } catch (e) {}
            }
        }
        onExited: root.probing = false
    }
    function guessKeyboard() {
        if (kbTouched || !pc || !pc.kb_guess) return
        for (const l of layouts)
            if (l.layout === pc.kb_guess && !l.variant) { kb = l.layout; kbVariant = ""; kbName = l.name }
        kb2 = pc.kb2_guess || ""
        if (step >= 2) applyKeyboard()
    }

    Process {
        id: layoutsProc
        running: true
        command: ["/usr/local/bin/felineos-install", "layouts"]
        stdout: SplitParser {
            onRead: line => {
                try { root.layouts = JSON.parse(line) } catch (e) { return }
                root.guessKeyboard()
            }
        }
    }

    Process {
        id: tzProc
        running: true
        property var acc: []
        command: ["timedatectl", "list-timezones"]
        stdout: SplitParser { onRead: line => tzProc.acc.push(line) }
        onExited: root.timezones = acc
    }

    Process {
        id: netProc
        command: ["curl", "-sfI", "--max-time", "8", "https://archlinux.org"]
        onExited: (code) => {
            root.online = code === 0; root.checkingNet = false
            // Online now: guess the timezone and keyboard again if they weren't known.
            if (root.online && !root.tz && !probeProc.running) { root.probing = true; probeProc.running = true }
        }
    }
    function checkNet() { checkingNet = true; netProc.running = true }

    function launch(cmd) { Quickshell.execDetached(cmd) }

    Process {
        id: pkgProc
        property string want: ""
        command: ["sudo", "-n", "/usr/local/bin/felineos-install", "checkpkgs"].concat(want.split(/\s+/).filter(s => s))
        stdout: SplitParser { onRead: line => { try { root.pkgCheck = JSON.parse(line); root.pkgChecked = pkgProc.want } catch (e) {} } }
    }
    function checkPkgs() { pkgCheck = null; pkgProc.want = extraPkgs.trim(); pkgProc.running = true }

    Process {
        id: installProc
        command: ["sudo", "-n", "/usr/local/bin/felineos-install", "run"]
        stdinEnabled: true
        onStarted: write(root.answers())
        stdout: SplitParser {
            onRead: line => {
                if (line.startsWith("@@PROGRESS ")) {
                    const rest = line.slice(11)
                    const sp = rest.indexOf(" ")
                    root.percent = parseInt(rest.slice(0, sp))
                    root.status = rest.slice(sp + 1)
                } else if (line.startsWith("@@ERROR ")) {
                    root.error = root.nl(line.slice(8))
                    root.showLog = true
                } else if (line.startsWith("@@DONE ")) {
                    try { root.done = JSON.parse(line.slice(7)) } catch (e) { root.done = {} }
                } else {
                    // Details: the last 300 lines.
                    let t = root.logText + line + "\n"
                    const lines = t.split("\n")
                    if (lines.length > 300) t = lines.slice(lines.length - 300).join("\n")
                    root.logText = t
                }
            }
        }
        onExited: (code) => {
            root.installing = false
            if (root.done) { root.password = ""; root.password2 = "" }   // kept for "Try again"
            if (!root.done && !root.error)
                root.error = "The installer stopped unexpectedly (exit code " + code + "). See the details below or /tmp/felineos-install.log."
        }
    }

    Timer { id: tipTimer; interval: 9000; repeat: true; running: root.installing; onTriggered: root.tip = (root.tip + 1) % root.tips.length }
    property int tip: 0
    readonly property var tips: [
        "Super+Space opens the app launcher, Super+I the settings.",
        "Click the power button in the bar for the felineOS panel: power mode, updates and more.",
        "Before every update felineOS takes a snapshot. A bad update? Click Undo in the felineOS panel.",
        "Settings → Colors can take the colors from your wallpaper.",
        "Steam, Proton, GameMode and MangoHud are installed and ready for games.",
        "Point at the island at the top of the screen to see CPU, GPU and temperatures."
    ]

    // ---- the window ----------------------------------------------------------------
    FloatingWindow {
        id: win
        title: "felineOS installer"
        implicitWidth: 1100
        implicitHeight: 720
        color: root.c.base
        // Small screens (also big ones with a high scale): a slim sidebar, and no logo in it.
        readonly property bool narrow: width < 900
        readonly property bool low: height < 560
        readonly property bool tiny: narrow && height < 420   // the sidebar has room for icons only

        // sidebar
        Rectangle {
            id: side
            x: 14; y: 14
            width: win.narrow ? 88 : 250; height: parent.height - 28
            radius: 20
            color: root.c.surface

            Column {
                x: win.narrow ? 8 : 22; y: win.low ? 14 : 24
                spacing: 6
                Row {
                    visible: !win.low
                    x: win.narrow ? 14 : 0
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
                        Txt { text: "installer"; color: root.c.subtext; font.pixelSize: 12 }
                    }
                }
                Item { visible: !win.low; width: 1; height: 22 }
                Repeater {
                    model: root.steps
                    Rectangle {
                        id: stepRow
                        required property var modelData
                        required property int index
                        readonly property bool isDone: index < root.step
                        readonly property bool isNow: index === root.step
                        width: win.narrow ? 72 : 206; height: win.tiny ? 24 : 40; radius: win.tiny ? 10 : 14
                        color: isNow ? root.c.accent : "transparent"
                        Grid {
                            x: win.narrow ? (parent.width - width) / 2 : 14
                            anchors.verticalCenter: parent.verticalCenter
                            columns: win.narrow ? 1 : 2   // slim: the name below the icon
                            spacing: win.narrow ? 0 : 12
                            verticalItemAlignment: Grid.AlignVCenter
                            horizontalItemAlignment: win.narrow ? Grid.AlignHCenter : Grid.AlignLeft
                            Txt {
                                width: win.narrow ? undefined : 20
                                text: stepRow.isDone ? "󰄬" : stepRow.modelData.icon
                                color: stepRow.isNow ? root.c.base : (stepRow.isDone ? root.c.accent : root.c.subtext)
                                font.pixelSize: 17
                            }
                            Txt {
                                visible: !win.tiny
                                text: stepRow.modelData.name
                                color: stepRow.isNow ? root.c.base : (stepRow.isDone ? root.c.text : root.c.subtext)
                                font.pixelSize: win.narrow ? 10 : 14
                                font.bold: stepRow.isNow
                            }
                        }
                    }
                }
            }
            // Help on/off (beginner/advanced), changeable on every step.
            Column {
                x: win.narrow ? (parent.width - width) / 2 : 22
                anchors.bottom: parent.bottom
                anchors.bottomMargin: win.narrow ? 10 : 20
                spacing: 10
                visible: root.modeChosen && root.step < 6
                Grid {
                    columns: win.narrow ? 1 : 2
                    spacing: win.narrow ? 2 : 10
                    verticalItemAlignment: Grid.AlignVCenter
                    horizontalItemAlignment: Grid.AlignHCenter
                    Rectangle {
                        width: 40; height: 22; radius: 11
                        color: root.beginner ? root.c.accent : root.c.muted
                        Rectangle {
                            width: 16; height: 16; radius: 8; y: 3
                            x: root.beginner ? 21 : 3
                            color: root.c.base
                            Behavior on x { NumberAnimation { duration: 150 } }
                        }
                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.beginner = !root.beginner }
                    }
                    Txt { visible: !win.tiny; text: win.narrow ? "Help" : "Help texts"; color: root.c.subtext; font.pixelSize: win.narrow ? 10 : 12 }
                }
                Txt {
                    visible: !win.narrow
                    text: "=^.^=  step " + (root.step + 1) + " of " + root.steps.length
                    color: root.c.muted; font.pixelSize: 12
                }
            }
        }

        // pages
        // How much there is to say depends on the PC and on what happened, and the window
        // can be small: every page scrolls. (The last one has no buttons below, so their
        // room is free.)
        Flickable {
            id: page
            x: side.width + 14 + margin
            y: win.low ? 20 : 30
            readonly property int margin: win.narrow ? 20 : 32
            width: parent.width - x - margin
            // (The "More below" line has its own place: a click too many on it mustn't
            // choose something on the page.)
            readonly property real room: parent.height - y - (root.step < 6 ? (win.low ? 74 : 80) : 24)
            readonly property bool scrolls: contentHeight > room + 1
            height: scrolls ? room - more.height : room
            contentHeight: body.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            interactive: scrolls
            clip: true
            // (not back to the top: a line that goes away makes the page shorter)
            onContentHeightChanged: contentY = Math.min(contentY, Math.max(0, contentHeight - height))
            // One page further (1) or back (-1), with a bit of the old one still in sight.
            function scrollBy(dir) {
                contentY = Math.max(0, Math.min(contentHeight - height, contentY + dir * Math.max(30, height - 30)))
            }
            Connections {
                target: root
                function onStepChanged() { page.contentY = 0 }
                // "Try again", an error, the end: what's new is at the top.
                function onInstallingChanged() { page.contentY = 0 }
            }
        }
        // Says that the page goes on; a click scrolls.
        Item {
            id: more
            visible: page.contentHeight - page.height - page.contentY > 4
            x: page.x; y: page.y + page.height
            width: page.width; height: 30
            Txt { anchors.centerIn: parent; text: "󰅀  More below"; color: root.c.accent; font.pixelSize: 12 }
            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                        onClicked: page.scrollBy(1) }
        }
        // The same by keyboard (keys that no text field and no list here uses).
        Shortcut { sequences: ["PgDown"]; onActivated: page.scrollBy(1) }
        Shortcut { sequences: ["PgUp"]; onActivated: page.scrollBy(-1) }
        Column {
            id: body
            parent: page.contentItem
            width: page.width

            // 0: Welcome -----------------------------------------------------------
            Column {
                visible: root.step === 0
                width: parent.width
                spacing: 16
                Title { text: "Welcome to felineOS" }
                Sub { text: "A gaming system with cats. Nothing on your PC changes until the Summary step." }
                Txt { text: "How much help do you want?"; font.pixelSize: 15; font.bold: true; topPadding: 6 }
                Row {
                    width: parent.width
                    spacing: 14
                    Choice {
                        id: newChoice
                        width: (parent.width - 14) / 2
                        height: Math.max(implicitHeight, proChoice.implicitHeight)
                        icon: "󰋗"; title: "I'm new to Linux"
                        text: "Every step explains what it means, with safe choices already picked."
                        selected: root.modeChosen && root.beginner
                        onPicked: { root.beginner = true; root.modeChosen = true }
                    }
                    Choice {
                        id: proChoice
                        width: (parent.width - 14) / 2
                        height: Math.max(implicitHeight, newChoice.implicitHeight)
                        icon: "󰆍"; title: "I know what I'm doing"
                        text: "Compact steps, plus the partition size and extra packages."
                        selected: root.modeChosen && !root.beginner
                        onPicked: { root.beginner = false; root.modeChosen = true }
                    }
                }
                Card {
                    width: parent.width
                    Column {
                        width: parent.width
                        spacing: 8
                        Txt { text: "This PC"; font.bold: true; font.pixelSize: 13 }
                        Check {
                            visible: root.probing
                            ok: true; icon: "󰔟"; text: "Looking at your PC…"
                        }
                        Check {
                            visible: !root.probing && root.pc !== null
                            ok: root.online
                            text: root.online ? "Connected to the internet" : "Not connected to the internet yet (next step)"
                        }
                        Check {
                            visible: !root.probing && root.pc !== null
                            ok: true
                            text: root.pc ? (root.pc.disks.length + (root.pc.disks.length === 1 ? " disk" : " disks") + " found, started in " + (root.pc.bootmode === "uefi" ? "UEFI" : "BIOS (legacy)") + " mode") : ""
                        }
                        Check {
                            visible: !!(root.pc && root.pc.secureboot)
                            ok: false
                            text: "Secure Boot is ON: turn it off in your BIOS/UEFI settings before starting the installed system."
                        }
                        Check {
                            visible: !root.probing && root.pc === null
                            ok: false
                            text: "Couldn't look at this PC. Try the text installer (app menu)."
                        }
                    }
                }
                // Started in BIOS mode: no dual boot. Said here, not only after choosing it.
                Card {
                    width: parent.width
                    visible: !!(root.pc && root.pc.dualboot_note)
                    IconNote {
                        width: parent.width
                        icon: "󰋼"; title: "On this PC, felineOS needs a whole disk"
                        text: root.pc ? root.nl(root.pc.dualboot_note) : ""
                    }
                }
            }

            // 1: Internet ----------------------------------------------------------
            Column {
                visible: root.step === 1
                width: parent.width
                spacing: 16
                Title { text: root.online ? "You're online" : "Connect to the internet" }
                Sub { text: root.online ? "felineOS downloads the newest versions of everything while it installs." : "The installer downloads felineOS, so it needs the internet. A cable works by itself; for Wi-Fi pick your network." }
                Row {
                    spacing: 10
                    visible: !root.online
                    Btn { icon: "󰖩"; label: "Choose a Wi-Fi network"; strong: true; onClicked: root.launch(["felineos-wifi"]) }
                    Btn { icon: root.checkingNet ? "󰔟" : "󰑐"; label: root.checkingNet ? "Checking…" : "Check again"; enabled: !root.checkingNet; onClicked: root.checkNet() }
                }
                Check { visible: root.online; ok: true; text: "Internet works" }
                Help {
                    text: "felineOS isn't copied from the USB stick: it's downloaded fresh, so you start with every update already installed. That takes about 2 GB."
                }
            }

            // 2: Keyboard ----------------------------------------------------------
            Column {
                visible: root.step === 2
                width: parent.width
                spacing: 14
                Title { text: "Keyboard layout" }
                Sub { text: "Pick the layout printed on your keyboard. You can change it later in Settings." }
                Field {
                    id: kbSearch
                    width: parent.width
                    icon: "󰍉"
                    placeholder: "Search, e.g. polish, german, dvorak"
                }
                Row {
                    width: parent.width
                    spacing: 14
                    height: Math.max(tryCard.implicitHeight, Math.min(root.beginner ? 300 : 380, page.room - (root.beginner ? 300 : 200)))
                    Card {
                        width: (parent.width - 14) * 0.55
                        height: parent.height
                        padding: 8
                        ListView {
                            id: kbList
                            width: parent.width
                            height: parent.height
                            clip: true
                            spacing: 3
                            // Show the chosen (or guessed) layout, not the top of the list.
                            function showSel() {
                                const m = model
                                for (let i = 0; i < m.length; i++)
                                    if (m[i].layout === root.kb && m[i].variant === root.kbVariant) { positionViewAtIndex(i, ListView.Center); return }
                            }
                            onModelChanged: Qt.callLater(showSel)
                            onVisibleChanged: if (visible) Qt.callLater(showSel)
                            model: {
                                const q = kbSearch.text.trim().toLowerCase()
                                return root.layouts.filter(l => q ? (l.name.toLowerCase().indexOf(q) >= 0 || l.layout === q) : !l.variant)
                            }
                            delegate: Rectangle {
                                id: kbRow
                                required property var modelData
                                readonly property bool sel: root.kb === modelData.layout && root.kbVariant === modelData.variant
                                width: kbList.width; height: 40; radius: 12
                                color: sel ? root.c.accent : (kbHover.containsMouse ? root.c.muted : "transparent")
                                Row {
                                    x: 10; anchors.verticalCenter: parent.verticalCenter; spacing: 10
                                    Rectangle {
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 36; height: 22; radius: 6
                                        color: kbRow.sel ? root.c.base : root.c.muted
                                        Txt { anchors.centerIn: parent; text: kbRow.modelData.layout.toUpperCase(); color: kbRow.sel ? root.c.accent : root.c.text; font.pixelSize: 10; font.bold: true }
                                    }
                                    Txt { anchors.verticalCenter: parent.verticalCenter; text: kbRow.modelData.name; color: kbRow.sel ? root.c.base : root.c.text; font.pixelSize: 13; font.bold: kbRow.sel; width: kbList.width - 80; elide: Text.ElideRight }
                                }
                                MouseArea { id: kbHover; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                    onClicked: root.setKeyboard(kbRow.modelData.layout, kbRow.modelData.variant, kbRow.modelData.name) }
                            }
                        }
                    }
                    Card {
                        id: tryCard
                        width: (parent.width - 14) * 0.45
                        height: parent.height
                        Column {
                            width: parent.width
                            spacing: 10
                            Txt { text: "Try it"; font.bold: true; font.pixelSize: 14 }
                            Txt { width: parent.width; wrapMode: Text.Wrap; text: "Type a few letters to check " + root.kbName + ":"; color: root.c.subtext; font.pixelSize: 12 }
                            Field { width: parent.width; placeholder: "e.g. zażółć gęślą jaźń" }
                            Txt {
                                visible: !root.kbTouched && !!(root.pc && (root.pc.kb_guess !== "us" || root.pc.kb2_guess))
                                width: parent.width; wrapMode: Text.Wrap
                                text: "󰆋  Guessed from your location"
                                color: root.c.accent2; font.pixelSize: 12
                            }
                            Txt { text: "Second layout (optional)"; color: root.c.subtext; font.pixelSize: 12; topPadding: 4 }
                            Flow {
                                width: parent.width
                                spacing: 6
                                Repeater {
                                    model: {
                                        const m = [ { l: "", n: "None" }, { l: "us", n: "English (US)" }, { l: "gb", n: "English (UK)" },
                                                    { l: "de", n: "German" }, { l: "ru", n: "Russian" }, { l: "ua", n: "Ukrainian" } ]
                                        // A guessed second layout that isn't one of these (Greek, Hebrew ...).
                                        if (root.kb2 && !m.some(x => x.l === root.kb2)) m.push({ l: root.kb2, n: root.nameOf(root.kb2) })
                                        return m
                                    }
                                    Chip {
                                        required property var modelData
                                        visible: modelData.l !== root.kb
                                        label: modelData.n
                                        selected: root.kb2 === modelData.l
                                        onPicked: root.setKeyboard2(modelData.l)
                                    }
                                }
                            }
                            Txt { visible: root.kb2 !== ""; width: parent.width; wrapMode: Text.Wrap; text: "Switch layouts with Alt+Shift"; color: root.c.subtext; font.pixelSize: 11 }
                        }
                    }
                }
                Help {
                    text: "The layout decides which letter each key types. Most keyboards in a country use that country's layout: in Poland that's simply \"Polish\". If you also type in English, add it as a second layout and switch with Alt+Shift."
                }
            }

            // 3: Disk --------------------------------------------------------------
            Column {
                visible: root.step === 3
                width: parent.width
                spacing: 12
                Title { text: "Where should felineOS go?" }
                Sub { text: root.disk ? "Nothing changes until you press Install at the end." : "First pick the disk. Nothing changes until you press Install at the end." }
                // disks
                Flow {
                    width: parent.width
                    spacing: 8
                    Repeater {
                        model: root.pc ? root.pc.disks : []
                        Chip {
                            required property var modelData
                            icon: "󰋊"
                            label: (modelData.model || modelData.name.replace("/dev/", "")) + "  " + root.size(modelData.size) + "  · " + root.diskContents(modelData)
                            selected: root.disk === modelData.name
                            onPicked: {
                                if (root.disk !== modelData.name) root.mode = ""
                                root.disk = modelData.name; root.diskId = modelData.id; root.alongConfirmed = false; root.sizeGib = 0
                            }
                        }
                    }
                }
                Txt {
                    visible: text !== "" && root.mode === ""   // (after that the space is needed)
                    width: parent.width; wrapMode: Text.Wrap; color: root.c.subtext; font.pixelSize: 11
                    text: root.pc && root.pc.left_out ? root.pc.left_out : ""
                }
                Row {
                    width: parent.width
                    spacing: 14
                    visible: root.diskInfo !== null
                    Choice {
                        id: nextChoice
                        width: (parent.width - 14) / 2
                        height: Math.max(implicitHeight, eraseChoice.implicitHeight)
                        icon: "󰍺"; title: "Next to " + root.other
                        text: root.diskInfo && root.diskInfo.alongside_problem
                              ? root.nl(root.diskInfo.alongside_problem).split("\n")[0]
                              : "Keeps " + root.other + " and your files. Pick the system at each start."
                        enabled: !!(root.diskInfo && !root.diskInfo.alongside_problem)
                        selected: root.mode === "alongside"
                        onPicked: root.mode = "alongside"
                    }
                    Choice {
                        id: eraseChoice
                        width: (parent.width - 14) / 2
                        height: Math.max(implicitHeight, nextChoice.implicitHeight)
                        icon: "󰆴"; title: "Erase the whole disk"
                        text: root.diskInfo && root.diskInfo.erase_problem ? root.diskInfo.erase_problem
                              : "Everything on this disk is deleted. Simplest for a PC that's only felineOS."
                        enabled: !!(root.diskInfo && !root.diskInfo.erase_problem)
                        selected: root.mode === "erase"
                        onPicked: { root.mode = "erase"; root.alongConfirmed = false }
                    }
                }
                // Not enough free space etc.: the full how-to.
                Card {
                    width: parent.width
                    visible: !!(root.diskInfo && root.diskInfo.alongside_problem && root.diskInfo.alongside_problem.indexOf("\\n") >= 0 && root.beginner)
                    Txt { width: parent.width; wrapMode: Text.Wrap; color: root.c.subtext; font.pixelSize: 12
                          text: root.diskInfo ? root.nl(root.diskInfo.alongside_problem) : "" }
                }
                DiskBars { width: parent.width; visible: root.diskInfo !== null && root.mode !== "" }
                // advanced: size
                Card {
                    width: parent.width
                    visible: root.mode === "alongside" && !root.beginner && root.diskInfo !== null && !root.diskInfo.alongside_problem
                    Column {
                        width: parent.width
                        spacing: 8
                        Txt { text: "felineOS gets " + (root.sizeGib > 0 ? root.sizeGib + " GB" : "all " + root.gib(root.diskInfo ? root.diskInfo.free : 0) + " GB") + " of the free space"; font.pixelSize: 13; font.bold: true }
                        Slider {
                            width: parent.width
                            from: root.pc ? root.pc.min_gib : 32
                            to: root.diskInfo ? Math.max(from, Math.floor(root.diskInfo.free / 1073741824)) : 100
                            value: root.sizeGib > 0 ? root.sizeGib : to
                            onMoved: v => root.sizeGib = (v >= to ? 0 : v)
                        }
                    }
                }
                Card {
                    width: parent.width
                    visible: root.mode === "alongside" && root.diskInfo !== null && !root.diskInfo.alongside_problem
                    Column {
                        width: parent.width
                        spacing: 8
                        Txt {
                            visible: !!(root.diskInfo && root.diskInfo.bitlocker)
                            width: parent.width; wrapMode: Text.Wrap; color: root.c.urgent; font.pixelSize: 12
                            text: "󰌾  BitLocker is on: Windows may ask for its recovery key at the next start. Suspend BitLocker in Windows first, or have the key ready (aka.ms/myrecoverykey)."
                        }
                        Tick {
                            width: parent.width
                            checked: root.alongConfirmed
                            text: root.nextToWindows ? "I backed up my important files, turned off Fast Startup in Windows and shut Windows down (not hibernated)."
                                                     : "I backed up my important files and shut the other system down (not hibernated)."
                            onToggled: root.alongConfirmed = !root.alongConfirmed
                        }
                    }
                }
                Help {
                    text: root.mode === "alongside"
                          ? "Dual boot: felineOS goes into the empty space next to " + root.other + ". At every start a menu lets you pick the system." + (root.nextToWindows ? " Windows' \"Fast Startup\" locks the disk, so it has to be off." : "")
                          : "felineOS uses btrfs: before every update it takes a snapshot, a copy of the system you can go back to from the boot menu if an update breaks something."
                }
            }

            // 4: Account -----------------------------------------------------------
            Column {
                visible: root.step === 4
                width: parent.width
                spacing: 12
                Title { text: "Your account" }
                Row {
                    width: parent.width
                    spacing: 14
                    Column {
                        width: (parent.width - 14) / 2
                        spacing: 6
                        Label { text: "Your name" }
                        Field {
                            width: parent.width
                            placeholder: "e.g. Alex Kowalski"
                            onEdited: t => {
                                root.fullname = t
                                if (!root.usernameEdited)
                                    root.username = t.trim().split(/\s+/)[0].toLowerCase()
                                        .normalize("NFD").replace(/[\u0300-\u036f]/g, "").replace(/ł/g, "l").replace(/[^a-z0-9_-]/g, "")
                            }
                        }
                    }
                    Column {
                        width: (parent.width - 14) / 2
                        spacing: 6
                        Label { text: "User name (to log in)" }
                        Field { width: parent.width; text: root.username; onEdited: t => { root.username = t; root.usernameEdited = true } }
                        Warn { text: root.username ? root.usernameProblem() : "" }
                    }
                }
                Row {
                    width: parent.width
                    spacing: 14
                    Column {
                        width: (parent.width - 14) / 2
                        spacing: 6
                        Label { text: "Password" }
                        Field { id: pw1; width: parent.width; secret: true; onEdited: t => { root.password = t; root.retypePassword = false } }
                    }
                    Column {
                        width: (parent.width - 14) / 2
                        spacing: 6
                        Label { text: "Password again" }
                        Field { id: pw2; width: parent.width; secret: true; onEdited: t => root.password2 = t }
                        Warn { text: root.password2 ? root.passwordProblem() : "" }
                    }
                }
                Warn {
                    text: root.retypePassword ? "The keyboard layout changed: please type the password again, with the new layout." : ""
                }
                Column {
                    width: (parent.width - 14) / 2
                    spacing: 6
                    Label { text: "Computer name" }
                    Field { width: parent.width; text: root.hostname; onEdited: t => root.hostname = t }
                    Warn { text: root.hostnameProblem() }
                }
                Help {
                    text: "Your password unlocks the screen and is also asked when you install apps or change system settings (that's \"sudo\", admin rights). The computer name is how this PC shows up on your home network."
                }
            }

            // 5: Summary -----------------------------------------------------------
            Column {
                visible: root.step === 5
                width: parent.width
                spacing: 12
                Title { text: "Ready to install" }
                Card {
                    width: parent.width
                    Column {
                        width: parent.width
                        spacing: 6
                        Repeater {
                            model: [
                                { k: "Install", v: root.mode === "erase" ? "Erase the whole disk" : "Next to " + root.other },
                                { k: "Disk", v: root.diskInfo ? (root.diskInfo.model ? root.diskInfo.model + " (" + root.disk + ")" : root.disk) +
                                      (root.mode === "erase" ? ": EVERYTHING ON IT IS DELETED" : ": new " + (root.sizeGib > 0 && !root.beginner ? root.sizeGib + " GB" : root.size(root.diskInfo.free)) + " partition, the rest is kept") : "" },
                                { k: "Keyboard", v: root.kbName + (root.kb2 ? " + " + root.kb2.toUpperCase() : "") },
                                { k: "User", v: root.username + (root.fullname ? " (" + root.fullname + ")" : "") },
                                { k: "Computer", v: root.hostname }
                            ]
                            Row {
                                required property var modelData
                                spacing: 10
                                Txt { width: 110; text: modelData.k; color: root.c.subtext; font.pixelSize: 13 }
                                Txt { width: body.width - 160; text: modelData.v; wrapMode: Text.Wrap; font.pixelSize: 13
                                      color: modelData.v.indexOf("DELETED") >= 0 ? root.c.urgent : root.c.text }
                            }
                        }
                        Row {
                            spacing: 10
                            Txt { width: 110; text: "Time zone"; color: root.c.subtext; font.pixelSize: 13 }
                            Txt { text: root.tz || "(pick one)"; font.pixelSize: 13; color: root.tz ? root.c.text : root.c.urgent }
                            Txt { text: tzBox.visible ? "  hide" : "  change"; color: root.c.accent; font.pixelSize: 13
                                  MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: tzBox.visible = !tzBox.visible } }
                        }
                    }
                }
                Card {
                    id: tzBox
                    width: parent.width
                    visible: false
                    Column {
                        width: parent.width
                        spacing: 8
                        Field { id: tzSearch; width: parent.width; icon: "󰍉"; placeholder: "Search a city, e.g. warsaw" }
                        ListView {
                            id: tzList
                            width: parent.width; height: 120; clip: true
                            model: {
                                const q = tzSearch.text.trim().toLowerCase().replace(/ /g, "_")
                                return q ? root.timezones.filter(t => t.toLowerCase().indexOf(q) >= 0).slice(0, 50) : []
                            }
                            delegate: Rectangle {
                                required property string modelData
                                width: tzList.width; height: 30; radius: 8
                                color: root.tz === modelData ? root.c.accent : "transparent"
                                Txt { x: 10; anchors.verticalCenter: parent.verticalCenter; text: modelData; font.pixelSize: 13
                                      color: root.tz === parent.modelData ? root.c.base : root.c.text }
                                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.tz = parent.modelData }
                            }
                        }
                    }
                }
                // advanced extras
                Card {
                    width: parent.width
                    visible: !root.beginner
                    Column {
                        width: parent.width
                        spacing: 8
                        Txt { text: "Extras"; font.bold: true; font.pixelSize: 13 }
                        Row {
                            width: parent.width
                            spacing: 8
                            Field { id: pkgField; width: parent.width - 120; placeholder: "Extra packages, e.g. obs-studio discord"; onEdited: t => root.extraPkgs = t }
                            Btn { width: 112; label: pkgProc.running ? "Checking…" : "Check"; enabled: root.extraPkgs.trim() !== "" && !pkgProc.running; onClicked: root.checkPkgs() }
                        }
                        Warn {
                            text: {
                                if (root.extraPkgs.trim() === "") return ""
                                if (!root.pkgCheck || root.pkgChecked !== root.extraPkgs.trim()) return "Press Check before installing."
                                if (root.pkgCheck.error) return root.pkgCheck.error
                                if (!root.pkgCheck.ok) return "Not found: " + root.pkgCheck.missing.join(" ") + " (only Arch and felineOS repos; add AUR apps later)"
                                return ""
                            }
                        }
                        Txt { visible: !!(root.pkgCheck && root.pkgCheck.ok && root.pkgChecked === root.extraPkgs.trim()); text: "󰄬  All found"; color: root.c.accent; font.pixelSize: 12 }
                        Tick { width: parent.width; checked: !root.noGaming; text: "Gaming set: Steam, Proton tools, GameMode, MangoHud"; onToggled: root.noGaming = !root.noGaming }
                    }
                }
                Help {
                    text: root.mode === "erase"
                          ? "When you press Install, the disk above is erased. Make sure nothing on it is still needed. Installing takes 10–30 minutes, depending on your internet."
                          : "Your other system and its files stay. Installing takes 10–30 minutes, depending on your internet."
                }
            }

            // 6: Install -----------------------------------------------------------
            Column {
                visible: root.step === 6
                width: parent.width
                spacing: 14
                Title {
                    text: root.done ? "felineOS is installed!" : (root.error ? "Something went wrong" : "Installing felineOS…")
                }
                // progress
                Column {
                    visible: !root.done && !root.error
                    width: parent.width
                    spacing: 8
                    Rectangle {
                        width: parent.width; height: 14; radius: 7
                        color: root.c.muted
                        Rectangle {
                            width: parent.width * root.percent / 100; height: parent.height; radius: 7
                            color: root.c.accent
                            Behavior on width { NumberAnimation { duration: 400 } }
                        }
                    }
                    Txt { text: "Keep this window open until it's done."; color: root.c.subtext; font.pixelSize: 11 }
                    Row {
                        width: parent.width
                        Txt { width: parent.width - 60; text: root.status; color: root.c.subtext; font.pixelSize: 13; elide: Text.ElideRight }
                        Txt { width: 60; horizontalAlignment: Text.AlignRight; text: root.percent + " %"; font.pixelSize: 13; font.bold: true }
                    }
                    Card {
                        width: parent.width
                        IconText { width: parent.width; icon: "󰛨"; iconColor: root.c.accent2; iconSize: 18; text: root.tips[root.tip]; font.pixelSize: 13 }
                    }
                }
                // done
                Column {
                    visible: root.done !== null
                    width: parent.width
                    spacing: 10
                    Sub { text: "Remove the USB stick when the screen goes dark, then log in as \"" + (root.done ? root.done.user : "") + "\"." }
                    Card {
                        width: parent.width
                        visible: !!(root.done && root.done.mode === "alongside")
                        Txt { width: parent.width; wrapMode: Text.Wrap; font.pixelSize: 12; color: root.c.subtext
                              text: "At every start the felineOS boot menu lets you pick felineOS or " + root.other + ". The PC's own boot menu (often F12) works too." + (!root.nextToWindows ? "" : " If Windows shows the wrong time afterwards, run this in a Windows admin terminal:\nreg add HKLM\\SYSTEM\\CurrentControlSet\\Control\\TimeZoneInformation /v RealTimeIsUniversal /d 1 /t REG_DWORD /f") }
                    }
                    Card {
                        width: parent.width
                        visible: !!(root.done && root.done.broken_libs && root.done.broken_libs.length)
                        Txt { width: parent.width; wrapMode: Text.Wrap; font.pixelSize: 12; color: root.c.accent2
                              text: "Good to know: Arch Linux is in the middle of an update, and a few programs can't start yet. This fixes itself: in a few hours, click the update button in the bar." }
                    }
                    // What didn't work, although felineOS is installed.
                    Repeater {
                        model: root.done && root.done.notes ? root.done.notes : []
                        Card {
                            id: noteCard
                            required property string modelData
                            width: parent.width
                            Txt { width: parent.width; wrapMode: Text.Wrap; font.pixelSize: 12; color: root.c.accent2; text: noteCard.modelData }
                        }
                    }
                    Btn { icon: "󰜉"; label: "Restart now"; strong: true; onClicked: root.launch(["sudo", "-n", "systemctl", "reboot"]) }
                }
                // error
                Column {
                    visible: root.error !== ""
                    width: parent.width
                    spacing: 10
                    Card {
                        width: parent.width
                        Txt { width: parent.width; wrapMode: Text.Wrap; text: root.error; color: root.c.urgent; font.pixelSize: 13 }
                    }
                    Row {
                        spacing: 10
                        // Only once the installer has finished cleaning up (it holds the lock until then).
                        Btn { icon: "󰑐"; label: "Try again"; strong: true; enabled: !root.installing; onClicked: root.startInstall() }
                        Btn { icon: "󰁍"; label: "Back to the summary"; enabled: !root.installing; onClicked: { root.error = ""; root.step = 5 } }
                    }
                }
                // details
                Txt {
                    text: root.showLog ? "󰅃  Hide details" : "󰅀  Show details"
                    color: root.c.accent; font.pixelSize: 12
                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.showLog = !root.showLog }
                }
                Card {
                    visible: root.showLog
                    width: parent.width
                    height: 220
                    padding: 8
                    Flickable {
                        id: logFlick
                        width: parent.width; height: parent.height
                        clip: true
                        contentHeight: logBody.implicitHeight
                        onContentHeightChanged: contentY = Math.max(0, contentHeight - height)
                        Txt { id: logBody; width: logFlick.width; text: root.logText; font.pixelSize: 11; color: root.c.subtext; wrapMode: Text.WrapAnywhere }
                    }
                }
            }
        }

        // bottom buttons
        Row {
            anchors.right: parent.right
            anchors.rightMargin: page.margin
            anchors.bottom: parent.bottom
            anchors.bottomMargin: win.low ? 16 : 30
            spacing: 10
            visible: root.step < 6
            Btn { width: 120; icon: "󰁍"; label: "Back"; visible: root.step > 0; onClicked: root.back() }
            Btn {
                width: root.step === 5 ? (root.armed ? 330 : 210) : 140
                label: root.step === 5 ? (root.mode === "erase" ? (root.armed ? "Click again to erase " + root.disk.replace("/dev/", "") : "Erase and install") : "Install") : "Next"
                icon: root.step === 5 ? "󰇚" : "󰁔"
                strong: true
                danger: root.step === 5 && root.mode === "erase"
                enabled: root.canNext()
                onClicked: root.next()
            }
        }
    }

    // ---- building blocks -------------------------------------------------------------
    component Txt: Text { color: root.c.text; font.family: root.font }
    component Title: Txt { font.pixelSize: 26; font.bold: true }
    component Sub: Txt { width: parent ? parent.width : 400; wrapMode: Text.Wrap; color: root.c.subtext; font.pixelSize: 13 }
    component Label: Txt { color: root.c.subtext; font.pixelSize: 12 }
    component Warn: Txt { width: parent ? parent.width : 300; wrapMode: Text.Wrap; visible: text !== ""; color: root.c.urgent; font.pixelSize: 11 }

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

    // An icon (or another small item, e.g. a tick box) in front of a text: centered on the
    // text's FIRST line, whatever the font sizes are and however many lines there are.
    component IconText: Item {
        id: it
        property string icon
        property color iconColor: root.c.accent
        property int iconSize: 14
        property int spacing: 10
        property alias text: itText.text
        property alias color: itText.color
        property alias font: itText.font
        property alias textX: itText.x
        default property alias lead: itLead.data
        readonly property real lineHeight: itText.contentHeight / Math.max(1, itText.lineCount)
        readonly property real leadWidth: Math.max(itLead.width, icon ? itIcon.width : 0)
        readonly property real firstHeight: Math.max(itLead.height, icon ? itIcon.height : 0, lineHeight)
        implicitWidth: Math.ceil(itText.x + itText.implicitWidth)
        implicitHeight: Math.max(firstHeight, itText.y + itText.height)
        Item {
            id: itLead
            y: Math.round((it.firstHeight - height) / 2)
            width: childrenRect.width; height: childrenRect.height
        }
        Txt {
            id: itIcon
            y: Math.round((it.firstHeight - height) / 2)
            visible: text !== ""
            text: it.icon; color: it.iconColor; font.pixelSize: it.iconSize
        }
        Txt {
            id: itText
            x: it.leadWidth > 0 ? it.leadWidth + it.spacing : 0
            y: Math.round((it.firstHeight - it.lineHeight) / 2)
            width: it.width - x
            wrapMode: Text.Wrap
        }
    }

    // An icon with a title, and a longer text below the title.
    component IconNote: Column {
        id: note
        property string icon
        property string title
        property string text
        spacing: 3
        IconText { id: noteTitle; width: parent.width; icon: note.icon; iconColor: root.c.accent2; iconSize: 18
                   text: note.title; color: root.c.accent2; font.pixelSize: 12; font.bold: true }
        Txt { x: noteTitle.textX; width: parent.width - x; wrapMode: Text.Wrap; text: note.text; color: root.c.subtext; font.pixelSize: 12 }
    }

    // Beginner help ("What does this mean?").
    component Help: Rectangle {
        id: help
        property string text
        visible: root.beginner && text !== ""
        width: parent ? parent.width : 400
        implicitHeight: helpCol.implicitHeight + 24
        radius: 16
        color: "transparent"
        border.width: 1
        border.color: root.c.muted
        IconNote { id: helpCol; x: 14; y: 12; width: help.width - 28; icon: "󰋗"; title: "What does this mean?"; text: help.text }
    }

    component Btn: Rectangle {
        id: btn
        property string icon
        property string label
        property bool strong: false
        property bool danger: false
        property bool enabled: true
        signal clicked()
        implicitWidth: btnRow.implicitWidth + 32
        height: 44; radius: 14
        opacity: enabled ? 1 : 0.4
        color: strong ? (danger ? root.c.urgent : root.c.accent) : (btnHover.containsMouse && enabled ? root.c.muted : "transparent")
        border.width: strong ? 0 : 1
        border.color: root.c.muted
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

    // A big selectable card.
    component Choice: Rectangle {
        id: ch
        property string icon
        property string title
        property string text
        property bool selected: false
        property bool enabled: true
        signal picked()
        implicitHeight: Math.max(120, chCol.implicitHeight + 36)
        radius: 18
        opacity: enabled ? 1 : 0.5
        color: selected ? root.c.surface : root.c.base
        border.width: 2
        border.color: selected ? root.c.accent : root.c.muted
        Column {
            id: chCol
            x: 18; y: 18; width: ch.width - 60
            spacing: 8
            IconText { width: parent.width; icon: ch.icon; iconSize: 24; text: ch.title; font.pixelSize: 16; font.bold: true }
            Txt { width: parent.width; wrapMode: Text.Wrap; text: ch.text; color: root.c.subtext; font.pixelSize: 12 }
        }
        Rectangle {
            anchors.right: parent.right; anchors.top: parent.top; anchors.margins: 14
            width: 22; height: 22; radius: 11
            color: ch.selected ? root.c.accent : "transparent"
            border.width: 2; border.color: ch.selected ? root.c.accent : root.c.muted
            Txt { anchors.centerIn: parent; visible: ch.selected; text: "󰄬"; color: root.c.base; font.pixelSize: 13 }
        }
        MouseArea { anchors.fill: parent; cursorShape: ch.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor; onClicked: if (ch.enabled) ch.picked() }
    }

    component Chip: Rectangle {
        id: chip
        property string icon
        property string label
        property bool selected: false
        signal picked()
        implicitWidth: chipRow.implicitWidth + 24
        height: 34; radius: 17
        color: selected ? root.c.accent : (chipHover.containsMouse ? root.c.muted : root.c.base)
        border.width: selected ? 0 : 1
        border.color: root.c.muted
        IconText {
            id: chipRow
            anchors.centerIn: parent
            spacing: 6
            icon: chip.icon; iconColor: chip.selected ? root.c.base : root.c.accent
            text: chip.label; font.pixelSize: 12; font.bold: chip.selected; color: chip.selected ? root.c.base : root.c.text
        }
        MouseArea { id: chipHover; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: chip.picked() }
    }

    component Check: IconText {
        property bool ok: true
        width: parent ? parent.width : 400
        spacing: 8
        icon: ok ? "󰄬" : "󰀦"
        iconColor: ok ? root.c.accent : root.c.urgent
        color: ok ? root.c.text : root.c.urgent
        font.pixelSize: 13
    }

    component Tick: IconText {
        id: tick
        property bool checked: false
        signal toggled()
        font.pixelSize: 12
        Rectangle {
            width: 20; height: 20; radius: 6
            color: tick.checked ? root.c.accent : "transparent"
            border.width: 2; border.color: tick.checked ? root.c.accent : root.c.muted
            Txt { anchors.centerIn: parent; visible: tick.checked; text: "󰄬"; color: root.c.base; font.pixelSize: 12 }
        }
        MouseArea { parent: tick; anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: tick.toggled() }
    }

    component Field: Rectangle {
        id: field
        property string icon
        property string placeholder
        property bool secret: false
        property alias text: input.text
        signal edited(string t)
        height: 42; radius: 14
        color: root.c.base
        border.width: input.activeFocus ? 2 : 1
        border.color: input.activeFocus ? root.c.accent : root.c.muted
        Txt { id: fIcon; x: 14; visible: field.icon !== ""; anchors.verticalCenter: parent.verticalCenter; text: field.icon; color: root.c.accent; font.pixelSize: 16 }
        TextInput {
            id: input
            x: field.icon !== "" ? 40 : 14
            width: field.width - x - 14
            anchors.verticalCenter: parent.verticalCenter
            color: root.c.text
            selectionColor: root.c.accent
            selectedTextColor: root.c.base
            font.family: root.font
            font.pixelSize: 14
            clip: true
            echoMode: field.secret ? TextInput.Password : TextInput.Normal
            onTextEdited: field.edited(text)
            Txt { visible: !input.text && !input.activeFocus; text: field.placeholder; color: root.c.muted; font.pixelSize: 14 }
        }
        MouseArea { anchors.fill: parent; cursorShape: Qt.IBeamCursor; onClicked: input.forceActiveFocus(); z: -1 }
    }

    component Slider: Item {
        id: sl
        property real from: 0
        property real to: 100
        property real value: 50
        signal moved(int v)
        height: 28
        readonly property real frac: to > from ? (value - from) / (to - from) : 1
        Rectangle { y: 11; width: parent.width; height: 6; radius: 3; color: root.c.muted
            Rectangle { width: parent.width * sl.frac; height: 6; radius: 3; color: root.c.accent } }
        Rectangle { x: (sl.width - 22) * sl.frac; y: 3; width: 22; height: 22; radius: 11; color: root.c.accent2 }
        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            preventStealing: true   // (the page would scroll instead)
            function set(mx) { sl.moved(Math.round(sl.from + Math.max(0, Math.min(1, mx / sl.width)) * (sl.to - sl.from))) }
            onPressed: m => set(m.x)
            onPositionChanged: m => set(m.x)
        }
    }

    // Now / After bars for the chosen disk.
    component DiskBars: Rectangle {
        id: bars
        implicitHeight: barsCol.implicitHeight + 28
        radius: 16
        color: root.c.surface
        function partName(p) {
            if (p.type === "EFI System") return "EFI"
            if (p.type === "Microsoft reserved") return "MSR"
            if (p.fstype === "ntfs" || p.fstype === "BitLocker") return p.label && p.label !== "" && p.size < 20 * 1073741824 ? p.label : "Windows"
            return p.label || p.fstype || "partition"
        }
        function colorOf(p) {
            if (p.fstype === "ntfs" || p.fstype === "BitLocker") return "#4a90d9"
            if (p.type === "EFI System" || p.type === "Microsoft reserved" || p.type === "BIOS boot") return "#7a7f76"
            return "#8a7fd0"
        }
        readonly property var nowParts: {
            const d = root.diskInfo
            if (!d) return []
            const out = d.parts.map(p => ({ size: p.size, name: bars.partName(p), col: bars.colorOf(p) }))
            const used = d.parts.reduce((a, p) => a + p.size, 0)
            if (d.size - used > 1073741824) out.push({ size: d.size - used, name: "free", col: root.c.muted })
            return out
        }
        readonly property var afterParts: {
            const d = root.diskInfo
            if (!d) return []
            if (root.mode === "erase")
                return [{ size: 536870912, name: "EFI", col: "#7a7f76" }, { size: d.size - 536870912, name: "felineOS", col: root.c.accent, me: true }]
            const out = d.parts.map(p => ({ size: p.size, name: bars.partName(p), col: bars.colorOf(p) }))
            const used = d.parts.reduce((a, p) => a + p.size, 0)
            const free = d.size - used
            const mine = (root.sizeGib > 0 && !root.beginner) ? root.sizeGib * 1073741824 : d.free
            out.push({ size: mine, name: "felineOS", col: root.c.accent, me: true })
            if (free - mine > 1073741824) out.push({ size: free - mine, name: "free", col: root.c.muted })
            return out
        }
        Column {
            id: barsCol
            x: 16; y: 14; width: bars.width - 32
            spacing: 6
            Repeater {
                model: [ { label: "Now", parts: bars.nowParts }, { label: "After", parts: bars.afterParts } ]
                Column {
                    id: barBlock
                    required property var modelData
                    width: barsCol.width
                    spacing: 4
                    Txt { text: barBlock.modelData.label; color: root.c.subtext; font.pixelSize: 11 }
                    Row {
                        id: barRow
                        width: parent.width
                        height: 28
                        spacing: 3
                        readonly property real total: barBlock.modelData.parts.reduce((a, p) => a + p.size, 0)
                        Repeater {
                            model: barBlock.modelData.parts
                            Rectangle {
                                required property var modelData
                                width: Math.max(6, (barRow.width - 3 * barBlock.modelData.parts.length) * modelData.size / Math.max(1, barRow.total))
                                height: 28; radius: 8
                                color: modelData.col
                                Txt {
                                    anchors.centerIn: parent
                                    visible: parent.width > implicitWidth + 12
                                    text: parent.modelData.name + "  " + root.size(parent.modelData.size)
                                    color: parent.modelData.me ? root.c.base : root.c.text
                                    font.pixelSize: 11; font.bold: !!parent.modelData.me
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
