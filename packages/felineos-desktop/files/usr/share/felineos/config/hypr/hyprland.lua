-- felineOS default Hyprland config
-- Installed by the felineos-desktop package to /usr/share/felineos/config/hypr/hyprland.lua.
-- Users load it from ~/.config/hypr/hyprland.lua via dofile() (see /etc/skel), then
-- override whatever they like below that line. Don't edit this file directly:
-- package updates replace it.
-- Based on the official Hyprland 0.57 example config (Lua).
-- Docs: https://wiki.hypr.land/configuring/
--
-- Colors come from the current theme (Settings > Colors, felineos-theme): see
-- hypr/colors.lua in ~/.config/felineos/theme or /usr/share/felineos/config.

------------------
---- MONITORS ----
------------------

-- "preferred" = the monitor's native resolution (1080p, 1440p, 4K...), detected
-- automatically. Many high-refresh monitors call 60 Hz their preferred mode,
-- so felineOS then switches each monitor to its highest refresh rate at that
-- same resolution (see bestRefresh below).
hl.monitor({
    output   = "",
    mode     = "preferred",
    position = "auto",
    scale    = "auto",
})

local configHome = os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")
local function fileExists(path)
    local f = io.open(path, "r")
    if f then f:close() end
    return f ~= nil
end

-- Monitor setup saved by the Displays tool (nwg-displays) wins over the default above.
local userMonitors = fileExists(configHome .. "/hypr/monitors.lua")
for _, name in ipairs({ "monitors.lua", "workspaces.lua" }) do
    if fileExists(configHome .. "/hypr/" .. name) then
        dofile(configHome .. "/hypr/" .. name)
    end
end

-- Highest refresh rate at the monitor's native resolution (e.g. 1080p 60 Hz ->
-- 1080p 100 Hz). Skipped when the user saved their own setup in Displays.
local function bestRefresh()
    if userMonitors then return end
    for _, m in ipairs(hl.get_monitors() or {}) do
        local modes = type(m.available_modes) == "table" and m.available_modes or {}
        local pref
        for _, md in ipairs(modes) do
            if md.preferred then pref = md end
        end
        if pref then
            local best = pref
            for _, md in ipairs(modes) do
                if md.width == pref.width and md.height == pref.height
                        and md.refresh_rate > best.refresh_rate + 0.5 then
                    best = md
                end
            end
            if best ~= pref then
                hl.monitor({
                    output   = m.name,
                    mode     = string.format("%dx%d@%.3f", best.width, best.height, best.refresh_rate),
                    position = "auto",
                    scale    = "auto",
                })
            end
        end
    end
end
bestRefresh()                        -- monitors already there (config reload)
hl.on("monitor.added", bestRefresh)  -- at startup and on hotplug


---------------
---- THEME ----
---------------

-- The user's theme (written by felineos-theme) wins over the default (Forest).
local function themeFile(rel)
    local user = configHome .. "/felineos/theme/" .. rel
    if fileExists(user) then return user end
    return "/usr/share/felineos/config/" .. rel
end
local theme = dofile(themeFile("hypr/colors.lua"))


---------------------
---- MY PROGRAMS ----
---------------------

local terminal    = "kitty"
local fileManager = "thunar"
local menu        = "felineos-menu"   -- fuzzel, with an error message if it can't start
local browser     = "firefox"


-------------------
---- AUTOSTART ----
-------------------

hl.on("hyprland.start", function ()
    -- Wallpaper (Settings > Wallpaper; felineos-wallpaper runs swaybg).
    hl.exec_cmd("felineos-wallpaper start")
    -- Bar and notifications in the current theme (or the user's own ~/.config/waybar, mako).
    hl.exec_cmd("felineos-waybar")
    hl.exec_cmd("felineos-mako")
    -- Dynamic island: time + CPU, temperature, RAM, fan at the top center
    -- (what it shows: ~/.config/felineos/island/island.conf, see felineos-island).
    hl.exec_cmd("felineos-island")
    -- felineOS panel (power button in the bar), started hidden so it opens at once.
    hl.exec_cmd("felineos-panel start")
    hl.exec_cmd("systemctl --user start hyprpolkitagent")
    -- Welcome window: at the first login after installing (later only if
    -- "Show at startup" is ticked). Opened again from the app menu or Settings.
    hl.exec_cmd("felineos-welcome --login")
    -- Idle: dim, lock, screen off, suspend (/usr/share/felineos/config/hypr/hypridle.conf).
    hl.exec_cmd("felineos-idle start")
end)


-------------------------------
---- ENVIRONMENT VARIABLES ----
-------------------------------

hl.env("XCURSOR_SIZE", "24")
hl.env("HYPRCURSOR_SIZE", "24")


-----------------------
---- LOOK AND FEEL ----
-----------------------

hl.config({
    general = {
        gaps_in  = 5,
        gaps_out = 12,

        border_size = 2,

        col = {
            active_border   = { colors = {"rgba(" .. theme.accent .. "ee)", "rgba(" .. theme.accent2 .. "ee)"}, angle = 45 },
            inactive_border = "rgba(" .. theme.muted .. "aa)",
        },

        resize_on_border = true,

        -- Lets fullscreen games skip the compositor's vsync (lower input latency),
        -- with the "immediate" window rules for games (WINDOWS AND WORKSPACES).
        -- https://wiki.hypr.land/configuring/extra/tearing/
        allow_tearing = true,

        layout = "dwindle",
    },

    decoration = {
        rounding       = 10,
        rounding_power = 2,

        active_opacity   = 1.0,
        inactive_opacity = 1.0,

        shadow = {
            enabled      = true,
            range        = 8,
            render_power = 3,
            color        = tonumber("ee" .. theme.shadow, 16),
        },

        blur = {
            enabled   = true,
            size      = 4,
            passes    = 2,
            vibrancy  = 0.1696,
        },
    },

    animations = {
        enabled = true,
    },
})

hl.curve("easeOutQuint",   { type = "bezier", points = { {0.23, 1},    {0.32, 1}    } })
hl.curve("linear",         { type = "bezier", points = { {0, 0},       {1, 1}       } })
hl.curve("almostLinear",   { type = "bezier", points = { {0.5, 0.5},   {0.75, 1}    } })
hl.curve("quick",          { type = "bezier", points = { {0.15, 0},    {0.1, 1}     } })
hl.curve("easy",           { type = "spring", mass = 1, stiffness = 238.1191, damping = 24.21279333 })

hl.animation({ leaf = "global",        enabled = true,  speed = 10,   bezier = "default" })
hl.animation({ leaf = "border",        enabled = true,  speed = 5.39, bezier = "easeOutQuint" })
hl.animation({ leaf = "windows",       enabled = true,  speed = 4.79, spring = "easy" })
hl.animation({ leaf = "windowsIn",     enabled = true,  speed = 4.1,  spring = "easy",         style = "popin 87%" })
hl.animation({ leaf = "windowsOut",    enabled = true,  speed = 1.49, bezier = "linear",       style = "popin 87%" })
hl.animation({ leaf = "fadeIn",        enabled = true,  speed = 1.73, bezier = "almostLinear" })
hl.animation({ leaf = "fadeOut",       enabled = true,  speed = 1.46, bezier = "almostLinear" })
hl.animation({ leaf = "fade",          enabled = true,  speed = 3.03, bezier = "quick" })
hl.animation({ leaf = "layers",        enabled = true,  speed = 3.81, bezier = "easeOutQuint" })
hl.animation({ leaf = "layersIn",      enabled = true,  speed = 4,    bezier = "easeOutQuint", style = "fade" })
hl.animation({ leaf = "layersOut",     enabled = true,  speed = 1.5,  bezier = "linear",       style = "fade" })
hl.animation({ leaf = "workspaces",    enabled = true,  speed = 1.94, bezier = "almostLinear", style = "fade" })

hl.config({
    dwindle = {
        preserve_split = true,
    },
})


----------------
----  MISC  ----
----------------

hl.config({
    misc = {
        force_default_wallpaper = 0,   -- our own wallpaper is drawn by felineos-wallpaper (see AUTOSTART)
        disable_hyprland_logo   = true,
        -- Uses VRR/FreeSync only for fullscreen apps (games), avoiding flicker on the desktop.
        vrr                     = 2,
        -- If the lock screen ever hangs or crashes, a new one may take over (the
        -- screen stays locked): Ctrl+Alt+F2, log in, run `felineos-lock --restart`.
        allow_session_lock_restore = true,
    },
})

hl.config({
    render = {
        -- Fullscreen games are shown directly by the GPU, skipping the compositor
        -- (lower input lag). 2 = only for windows that say they're games.
        -- If a fullscreen game flickers, set this to 0 in your hyprland.lua.
        direct_scanout = 2,
    },
    ecosystem = {
        -- Hyprland's own "what's new" window after its updates: felineOS updates
        -- Hyprland for you and documents changes itself.
        no_update_news = true,
    },
})


---------------
---- INPUT ----
---------------

hl.config({
    input = {
        kb_layout  = "us",
        kb_variant = "",
        kb_model   = "",
        kb_options = "",
        kb_rules   = "",

        follow_mouse = 1,
        sensitivity  = 0,

        touchpad = {
            natural_scroll = false,
        },
    },
})

hl.gesture({
    fingers = 3,
    direction = "horizontal",
    action = "workspace"
})


---------------------
---- KEYBINDINGS ----
---------------------

local mainMod = "SUPER"

hl.bind(mainMod .. " + Return", hl.dsp.exec_cmd(terminal))
hl.bind(mainMod .. " + Q", hl.dsp.window.close())
hl.bind(mainMod .. " + SHIFT + E", hl.dsp.exec_cmd("felineos-power"))
hl.bind(mainMod .. " + L", hl.dsp.exec_cmd("felineos-lock"))
hl.bind(mainMod .. " + E", hl.dsp.exec_cmd(fileManager))
hl.bind(mainMod .. " + V", hl.dsp.window.float({ action = "toggle" }))
hl.bind(mainMod .. " + F", hl.dsp.window.fullscreen({ action = "toggle" }))
hl.bind(mainMod .. " + Space", hl.dsp.exec_cmd(menu))
hl.bind(mainMod .. " + A", hl.dsp.exec_cmd(menu))       -- apps, like Super+Space
hl.bind(mainMod .. " + G", hl.dsp.exec_cmd("steam"))
hl.bind(mainMod .. " + B", hl.dsp.exec_cmd(browser))
hl.bind(mainMod .. " + I", hl.dsp.exec_cmd("felineos-settings"))
hl.bind(mainMod .. " + J", hl.dsp.layout("togglesplit"))
-- Screenshots: saved in Pictures/Screenshots and copied (felineos-screenshot).
-- The window shot is Super+Shift+Print: Alt+Print is the kernel's magic SysRq
-- key, which the kernel usually keeps for itself (it never reaches Hyprland).
-- Alt+Print stays bound for the PCs where it does get through (many keyboards
-- send it as SysRq, so both names are bound).
hl.bind("Print",                         hl.dsp.exec_cmd("felineos-screenshot area"))
hl.bind("SHIFT + Print",                 hl.dsp.exec_cmd("felineos-screenshot screen"))
hl.bind(mainMod .. " + SHIFT + Print",   hl.dsp.exec_cmd("felineos-screenshot window"))
hl.bind("ALT + Print",                   hl.dsp.exec_cmd("felineos-screenshot window"))
hl.bind("ALT + Sys_Req",                 hl.dsp.exec_cmd("felineos-screenshot window"))

hl.bind(mainMod .. " + left",  hl.dsp.focus({ direction = "left" }))
hl.bind(mainMod .. " + right", hl.dsp.focus({ direction = "right" }))
hl.bind(mainMod .. " + up",    hl.dsp.focus({ direction = "up" }))
hl.bind(mainMod .. " + down",  hl.dsp.focus({ direction = "down" }))

for i = 1, 10 do
    local key = i % 10
    hl.bind(mainMod .. " + " .. key,         hl.dsp.focus({ workspace = i }))
    hl.bind(mainMod .. " + SHIFT + " .. key, hl.dsp.window.move({ workspace = i }))
end

hl.bind(mainMod .. " + S",         hl.dsp.workspace.toggle_special("magic"))
hl.bind(mainMod .. " + SHIFT + S", hl.dsp.window.move({ workspace = "special:magic" }))

hl.bind(mainMod .. " + mouse_down", hl.dsp.focus({ workspace = "e+1" }))
hl.bind(mainMod .. " + mouse_up",   hl.dsp.focus({ workspace = "e-1" }))

hl.bind(mainMod .. " + mouse:272", hl.dsp.window.drag(),   { mouse = true })
hl.bind(mainMod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true })

hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd("wpctl set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+"), { locked = true, repeating = true })
hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd("wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"),      { locked = true, repeating = true })
hl.bind("XF86AudioMute",        hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"),     { locked = true })   -- no repeat: holding it would flip mute on and off
hl.bind("XF86AudioMicMute",     hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle"),   { locked = true })
hl.bind("XF86MonBrightnessUp",  hl.dsp.exec_cmd("brightnessctl -e4 -n2 set 5%+"),                  { locked = true, repeating = true })
hl.bind("XF86MonBrightnessDown",hl.dsp.exec_cmd("brightnessctl -e4 -n2 set 5%-"),                  { locked = true, repeating = true })
hl.bind("XF86AudioNext",  hl.dsp.exec_cmd("playerctl next"),       { locked = true })
hl.bind("XF86AudioPause", hl.dsp.exec_cmd("playerctl play-pause"), { locked = true })
hl.bind("XF86AudioPlay",  hl.dsp.exec_cmd("playerctl play-pause"), { locked = true })
hl.bind("XF86AudioPrev",  hl.dsp.exec_cmd("playerctl previous"),   { locked = true })


--------------------------------
---- WINDOWS AND WORKSPACES ----
--------------------------------

hl.window_rule({
    name  = "suppress-maximize-events",
    match = { class = ".*" },
    suppress_event = "maximize",
})

-- Settings tools open as centered floating windows (tiled they get squeezed
-- and their buttons end up off-screen).
hl.window_rule({
    name  = "felineos-settings-float",
    match = { class = "^(nwg-displays|nwg-look|blueman-manager|blueman-adapters|org.pulseaudio.pavucontrol|nm-connection-editor)$" },
    float  = true,
    center = true,
    size   = { "(monitor_w*0.7)", "(monitor_h*0.7)" },
})

-- Dialogs float centered; tiled they fill half the screen with the dialog in
-- one corner. zenity: the color wheel (Settings > Colors). The portal draws
-- the Open/Save file dialogs of every app (Settings > Wallpaper, Firefox...).
hl.window_rule({
    name  = "felineos-dialogs-float",
    match = { class = "^(org.gnome.Zenity|zenity)$" },
    float  = true,
    center = true,
})

hl.window_rule({
    name  = "felineos-file-dialogs-float",
    match = { class = "^(xdg-desktop-portal-gtk)$" },
    float  = true,
    center = true,
    size   = { "(monitor_w*0.6)", "(monitor_h*0.6)" },
})

-- The update terminal (bar button, felineos-update).
hl.window_rule({
    name  = "felineos-update-float",
    match = { class = "^(felineos-update)$" },
    float  = true,
    center = true,
    size   = { "(monitor_w*0.6)", "(monitor_h*0.6)" },
})

-- Games may tear (allow_tearing above) for lower input latency, in fullscreen
-- only: Steam games (class steam_app_N) and apps that say they're games. A game
-- with its own vsync turned on doesn't tear. Don't want it? In your hyprland.lua:
-- hl.config({ general = { allow_tearing = false } })
-- The same test finds games for the auto power mode (isGame, GAMES: AUTO POWER
-- MODE below, and running_games in felineos-powermode): change them together.
hl.window_rule({
    name  = "felineos-games-tearing",
    match = { class = "^(steam_app_[0-9]+)$" },
    immediate = true,
})
hl.window_rule({
    name  = "felineos-games-tearing-content",
    match = { content = "game" },
    immediate = true,
})

-- A fullscreen window (a game, a video) keeps the screen from dimming, locking
-- and turning off (hypridle.conf): playing with only a controller doesn't count
-- as using the PC, and not every game says it's busy by itself.
hl.window_rule({
    name  = "felineos-fullscreen-no-idle",
    match = { class = ".*" },
    idle_inhibit = "fullscreen",
})

hl.window_rule({
    -- Fix some dragging issues with XWayland
    name  = "fix-xwayland-drags",
    match = {
        class      = "^$",
        title      = "^$",
        xwayland   = true,
        float      = true,
        fullscreen = false,
        pin        = false,
    },
    no_focus = true,
})


------------------
---- KEYBOARD ----
------------------

-- The keyboard layout chosen in the installer or Settings > Keyboard
-- (felineos-keyboard) wins over the "us" default in INPUT above.
-- (pcall: a broken hand-edited keyboard.lua must not stop the rest of this config)
if fileExists(configHome .. "/hypr/keyboard.lua") then
    local ok, err = pcall(dofile, configHome .. "/hypr/keyboard.lua")
    if not ok then print("felineOS: ignoring keyboard.lua: " .. tostring(err)) end
end


---------------------------
---- PERFORMANCE+ MODE ----
---------------------------

-- Power mode "Performance+" (felineos-powermode, the felineOS panel): a light
-- desktop for more FPS. No blur, shadows, animations or rounded corners.
-- It stays on until another power mode is picked.
local stateHome = os.getenv("XDG_STATE_HOME") or (os.getenv("HOME") .. "/.local/state")
if fileExists(stateHome .. "/felineos/performance-plus") then
    hl.config({
        decoration = {
            rounding         = 0,
            active_opacity   = 1.0,
            inactive_opacity = 1.0,
            shadow = { enabled = false },
            blur   = { enabled = false },
        },
        animations = { enabled = false },
    })
end


--------------------------------
---- GAMES: AUTO POWER MODE ----
--------------------------------

-- Power mode "Auto: Performance while a game runs" (felineos-powermode auto,
-- off unless turned on in the panel or Settings > Power mode). Hyprland tells
-- felineos-powermode when the first game opens and when the last one closes;
-- the script decides what to do (nothing while auto is off).
-- Games: the same windows as the tearing rules above (Steam's steam_app_N
-- classes, apps that say they're games): change both together.
local function isGame(w)
    local class = w.class or ""
    return class:match("^steam_app_%d+$") ~= nil or w.content_type == "game"
end

-- The count last sent. nil after every login and config reload (Lua starts
-- fresh), so the first check is always sent: a boost left over from a logout
-- or a crash in the middle of a game is undone then.
-- Every change of the count is sent, not only "some" <-> "none": the script
-- counts the games again under its lock (these calls may arrive out of order),
-- so any later call also repairs a call that got lost (the script couldn't
-- start or gave up waiting for its lock). A lost call is noticed only at the
-- next change; the script keeps its saved mode until it has put it back, and
-- the first check at the next login tries again.
local gamesSent = nil

local function syncGames()
    local n = 0
    for _, w in ipairs(hl.get_windows() or {}) do   -- (open windows only)
        if isGame(w) then n = n + 1 end
    end
    if n ~= gamesSent then
        gamesSent = n
        hl.exec_cmd("felineos-powermode games " .. n)
    end
end

-- The events below only start a short timer; the windows are counted when it
-- fires. NEVER ask Hyprland about windows (hl.get_windows, w.class...) in a
-- window event itself: some come while Hyprland is changing or emptying its
-- window list, and reading the list then crashes all of Hyprland (0.57: at
-- every logout; pcall can't catch that). "hyprland.shutdown" can't guard
-- against it: a plain SIGTERM (reboot, power off) doesn't send it. Timers only
-- fire from Hyprland's main loop, between events, and never while it shuts down.
-- It also makes one check out of a burst of events (many windows opening).
local syncPending = false
local function syncSoon()
    if syncPending then return end
    hl.timer(function ()
        syncPending = false   -- first: an error below must not stop later checks
        syncGames()
    end, { timeout = 100, type = "oneshot" })
    syncPending = true
end

-- (Handlers and timers are dropped on every reload, so these never pile up.)
hl.on("hyprland.start", syncSoon)
-- After a reload. Not "config.reloaded": `Hyprland --verify-config` sends that
-- too, but has no main loop, and crashes at its end when a timer was started.
hl.on("config.props_refreshed", syncSoon)
hl.on("window.open",  syncSoon)
hl.on("window.class", syncSoon)   -- XWayland games may set it late
hl.on("window.close", syncSoon)   -- also when the game crashed or was killed
-- A game may say it's a game (content type) only after its window opened.
-- Hyprland has no event for that alone, so it's noticed at the window's next
-- rule check, focus or fullscreen change (a game going fullscreen, a click
-- into it). The tearing rule above sees it at the same moments.
hl.on("window.update_rules", syncSoon)
hl.on("window.fullscreen",   syncSoon)
hl.on("window.active",       syncSoon)
