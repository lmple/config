-- Hyprland 0.57+ reads only Lua (~/.config/hypr/hyprland.lua): the old
-- hyprlang hyprland.conf is ignored. hyprlock and hypridle still use .conf.
-- API reference: /usr/share/hypr/stubs/hl.meta.lua, wiki.hypr.land.

-- ─── NVIDIA env vars (must be set early) ────────────────────────────────────
hl.env("LIBVA_DRIVER_NAME", "nvidia")
hl.env("__GLX_VENDOR_LIBRARY_NAME", "nvidia")
hl.env("GBM_BACKEND", "nvidia-drm")
hl.env("NVD_BACKEND", "direct")
hl.env("__GL_GSYNC_ALLOWED", "0")
hl.env("__GL_VRR_ALLOWED", "0")

-- ─── Toolkit / Wayland env vars ─────────────────────────────────────────────
hl.env("XDG_SESSION_TYPE", "wayland")
hl.env("XDG_CURRENT_DESKTOP", "Hyprland")
hl.env("XDG_SESSION_DESKTOP", "Hyprland")
hl.env("GDK_BACKEND", "wayland,x11,*")
hl.env("QT_QPA_PLATFORM", "wayland;xcb")
-- KDE's settings for its apps (Dolphin): the palette's colour scheme and
-- dark icons, where they would open in light Breeze. Needs plasma-integration.
hl.env("QT_QPA_PLATFORMTHEME", "kde")
hl.env("QT_AUTO_SCREEN_SCALE_FACTOR", "1")
hl.env("QT_WAYLAND_DISABLE_WINDOWDECORATION", "1")
hl.env("SDL_VIDEODRIVER", "wayland")
hl.env("MOZ_ENABLE_WAYLAND", "1")
hl.env("ELECTRON_OZONE_PLATFORM_HINT", "auto")
-- GTK 4.20+ leaves dead keys (^ ~ ¨) to an input method on Wayland, and none
-- runs here: Ghostty lost them all. "simple" is GTK's own composing.
hl.env("GTK_IM_MODULE", "simple")

-- ─── Cursor ──────────────────────────────────────────────────────────────────
hl.env("XCURSOR_SIZE", "24")
hl.env("HYPRCURSOR_SIZE", "24")

-- ─── Monitors ────────────────────────────────────────────────────────────────
-- The laptop's own screen (eDP-1) always on the right, any other screen to
-- its left, whatever order they are found in
hl.monitor({ output = "eDP-1", mode = "preferred", position = "auto-right", scale = 1 })
hl.monitor({ output = "", mode = "preferred", position = "auto-left", scale = 1 })

-- ─── Startup ─────────────────────────────────────────────────────────────────
hl.on("hyprland.start", function()
    hl.exec_cmd("/usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1")
    hl.exec_cmd("hyprpaper")
    hl.exec_cmd("hypridle > /dev/null 2>&1")
    hl.exec_cmd("waybar > /dev/null 2>&1")
    -- Started here, not D-Bus activated: Plasma's daemon also claims
    -- org.freedesktop.Notifications, and whichever starts first wins
    hl.exec_cmd("mako")
    hl.exec_cmd("~/.config/hypr/battery-notify.sh")
    -- No nm-applet: Waybar's network pill connects, through nmtui
    hl.exec_cmd("emacs --daemon")
end)

-- ─── Theme ───────────────────────────────────────────────────────────────────
-- theme/build.py turns the palette theme/theme names into every app's
-- colours, this file's included (desktop/hypr/colors.lua). It runs on every load, so
-- `hyprctl reload` applies a switch or a palette change. Its exit status can't
-- be read here (Hyprland reaps its children first), so success is no output.
-- On a failure it writes nothing, and the last good colours stay in use.
local repo = '"$(dirname "$(dirname "$(realpath "$HOME/.config/hypr")")")"'
local function build_theme()
    -- An error raised here would stop the rest of this file loading, keys
    -- included, so a failure is reported instead
    local run = io.popen(repo .. "/theme/build.py 2>&1")
    local out = "could not start theme/build.py"
    if run then
        out = run:read("a")
        run:close()
    end
    if out == "" then
        -- After a reload Waybar is running; at login it starts later anyway
        os.execute("pkill -USR2 -x waybar")
        os.execute("makoctl reload 2>/dev/null")
        -- Ghostty reloads its config, the new theme file included
        os.execute("pkill -USR2 -x ghostty")
        return nil
    end
    return out
end
local theme_error = build_theme()
-- Gitignored (each machine has its own theme), so it is missing only when
-- the build has never succeeded here; then Hyprland's default borders show,
-- next to the error, rather than this file stopping before the keys
local ok, colors = pcall(dofile, os.getenv("HOME") .. "/.config/hypr/colors.lua")
if not ok then
    theme_error = (theme_error or "") .. "\n" .. tostring(colors)
    colors = {}
end
if theme_error then
    hl.notification.create({ text = "Theme not applied: " .. theme_error, timeout = 20000, color = colors.error })
end

-- ─── Look and feel ───────────────────────────────────────────────────────────
hl.config({
    general = {
        -- 2 px everywhere: gaps_in counts on both sides of a gap, and
        -- Waybar's side margins (waybar/config.jsonc) match gaps_out
        gaps_in = 1,
        gaps_out = 2,
        border_size = 2,
        col = {
            -- The palette's accent and border grey (see Theme above)
            active_border = colors.active_border,
            inactive_border = colors.inactive_border,
        },
        layout = "dwindle",
        resize_on_border = true,
    },

    decoration = {
        rounding = 8,
        active_opacity = 1.0,
        inactive_opacity = 0.95,
        blur = {
            enabled = true,
            size = 6,
            passes = 2,
            new_optimizations = true,
        },
    },

    animations = {
        enabled = true,
    },
})

hl.curve("myBezier", { type = "bezier", points = { { 0.05, 0.9 }, { 0.1, 1.05 } } })
hl.animation({ leaf = "windows", enabled = true, speed = 5, bezier = "myBezier" })
hl.animation({ leaf = "windowsOut", enabled = true, speed = 7, bezier = "default", style = "popin 80%" })
hl.animation({ leaf = "border", enabled = true, speed = 10, bezier = "default" })
hl.animation({ leaf = "fade", enabled = true, speed = 7, bezier = "default" })
hl.animation({ leaf = "workspaces", enabled = true, speed = 6, bezier = "default" })

-- ─── Input ───────────────────────────────────────────────────────────────────
hl.config({
    input = {
        -- Swiss French, as `localectl` reports; "ch" alone is Swiss German
        kb_layout = "ch",
        kb_variant = "fr",
        -- Caps Lock is another Ctrl, easier to reach for Emacs's chords
        kb_options = "ctrl:nocaps",
        follow_mouse = 1,
        -- The mouse wheel and TrackPoint scroll like the touchpad below.
        -- SUPER + wheel's workspace scroll follows, so it flips direction too.
        natural_scroll = true,
        touchpad = {
            natural_scroll = true,
            tap_to_click = true,
            -- Right click by pressing with two fingers, not in the corner of the pad
            clickfinger_behavior = true,
        },
        sensitivity = 0,
    },
})

-- ─── Layout ──────────────────────────────────────────────────────────────────
hl.config({
    dwindle = { preserve_split = true },
    master = { new_status = "master" },
})

-- ─── Misc ────────────────────────────────────────────────────────────────────
hl.config({
    misc = {
        force_default_wallpaper = 0,
        disable_hyprland_logo = true,
    },
    cursor = {
        no_hardware_cursors = true, -- NVIDIA draws a black hardware cursor
    },
    gestures = {
        workspace_swipe_distance = 300,
        workspace_swipe_invert = true,
        workspace_swipe_cancel_ratio = 0.5,
    },
})

hl.gesture({ fingers = 3, direction = "horizontal", action = "workspace" })

-- ─── Key bindings ────────────────────────────────────────────────────────────
local mod = "SUPER"

-- Prefix the main modifier: key("SHIFT + H") is "SUPER + SHIFT + H"
local function key(rest)
    return mod .. " + " .. rest
end

hl.bind(key("Return"), hl.dsp.exec_cmd("ghostty"))
hl.bind(key("Q"), hl.dsp.window.close())
hl.bind(key("M"), hl.dsp.exit())
-- Files: Emacs's dired (dirvish) first, on the daemon like Super+C; Dolphin
-- for what dired does poorly (drag and drop, phones, thumbnails)
hl.bind(key("E"), hl.dsp.exec_cmd("emacsclient -c -a '' -e '(dired \"~\")'"))
hl.bind(key("SHIFT + E"), hl.dsp.exec_cmd("dolphin"))
-- A frame on the Emacs daemon started above, so it opens at once; -a ''
-- starts a daemon first if that one died
hl.bind(key("C"), hl.dsp.exec_cmd("emacsclient -c -a ''"))
hl.bind(key("B"), hl.dsp.exec_cmd("firefox"))
hl.bind(key("V"), hl.dsp.window.float({ action = "toggle" }))
hl.bind(key("P"), hl.dsp.exec_cmd("wofi --show drun"))
-- Same launcher on Space too: the Plasma/macOS habit
hl.bind(key("space"), hl.dsp.exec_cmd("wofi --show drun"))
hl.bind(key("R"), hl.dsp.window.pseudo())
hl.bind(key("F"), hl.dsp.window.fullscreen({ action = "toggle" }))
-- Through logind, so hypridle's lock_cmd runs it: the same path as the idle
-- and before-sleep locks, and never two hyprlocks (hypridle.conf)
hl.bind(key("L"), hl.dsp.exec_cmd("loginctl lock-session"))
-- Lock, suspend, logout, reboot, shutdown (also Waybar's power button)
hl.bind(key("Escape"), hl.dsp.exec_cmd("~/.config/hypr/power-menu.sh"))

-- Alt+Tab / Alt+Shift+Tab (or Super): focus the next / previous window on
-- this workspace and raise it, so a floating one isn't left behind the others.
-- Cycles in order, not most-recently-used like Plasma's switcher.
local function cycle_windows(forward)
    return function()
        hl.dispatch(hl.dsp.window.cycle_next({ next = forward }))
        hl.dispatch(hl.dsp.window.alter_zorder({ mode = "top" }))
    end
end
hl.bind("ALT + Tab", cycle_windows(true))
hl.bind("ALT + SHIFT + Tab", cycle_windows(false))
hl.bind(key("Tab"), cycle_windows(true))
hl.bind(key("SHIFT + Tab"), cycle_windows(false))

-- Region screenshot, then copy, save or both (screenshot.sh). Super+Shift+S
-- too, for keyboards without a Print key.
local screenshot = "~/.config/hypr/screenshot.sh"
hl.bind("Print", hl.dsp.exec_cmd(screenshot))
hl.bind(key("SHIFT + S"), hl.dsp.exec_cmd(screenshot))

-- Screen brightness keys: 5% steps while held, also on the lock screen. The
-- kernel doesn't act on them itself here (no acpi_video backlight).
hl.bind(
    "XF86MonBrightnessUp",
    hl.dsp.exec_cmd("~/.config/hypr/brightness.sh up"),
    { repeating = true, locked = true }
)
hl.bind(
    "XF86MonBrightnessDown",
    hl.dsp.exec_cmd("~/.config/hypr/brightness.sh down"),
    { repeating = true, locked = true }
)

-- Volume keys: 5% steps while held, also on the lock screen. Capped at 100%:
-- wpctl would go on amplifying past it.
hl.bind(
    "XF86AudioRaiseVolume",
    hl.dsp.exec_cmd("wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+"),
    { repeating = true, locked = true }
)
hl.bind(
    "XF86AudioLowerVolume",
    hl.dsp.exec_cmd("wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"),
    { repeating = true, locked = true }
)
hl.bind(
    "XF86AudioMute",
    hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"),
    { locked = true }
)

local directions = {
    { arrow = "left", vim = "H", dx = -30, dy = 0 },
    { arrow = "right", vim = "L", dx = 30, dy = 0 },
    { arrow = "up", vim = "K", dx = 0, dy = -30 },
    { arrow = "down", vim = "J", dx = 0, dy = 30 },
}

for _, d in ipairs(directions) do
    -- Move focus. Arrows only: SUPER + L is the lock, so SUPER + H/J/K/L
    -- would be a set with one key missing.
    hl.bind(key(d.arrow), hl.dsp.focus({ direction = d.arrow }))
    -- Move window
    hl.bind(key("SHIFT + " .. d.vim), hl.dsp.window.move({ direction = d.arrow }))
    -- Resize, repeating while held
    hl.bind(
        key("ALT + " .. d.vim),
        hl.dsp.window.resize({ x = d.dx, y = d.dy, relative = true }),
        { repeating = true }
    )
end

-- Workspaces: SUPER + 1..9, 0 for 10; SUPER + SHIFT + 1..5 moves a window
for i = 1, 10 do
    hl.bind(key(tostring(i % 10)), hl.dsp.focus({ workspace = i }))
end
for i = 1, 5 do
    hl.bind(key("SHIFT + " .. i), hl.dsp.window.move({ workspace = i }))
end

-- Scroll through workspaces
hl.bind(key("mouse_down"), hl.dsp.focus({ workspace = "e+1" }))
hl.bind(key("mouse_up"), hl.dsp.focus({ workspace = "e-1" }))

-- Mouse window control
hl.bind(key("mouse:272"), hl.dsp.window.drag(), { mouse = true })
hl.bind(key("mouse:273"), hl.dsp.window.resize(), { mouse = true })

-- ─── This machine's own ──────────────────────────────────────────────────────
-- Gitignored, like doom/extra_config.el. Loaded last, its errors reported
-- rather than raised, so that a mistake in it can't cost the keys above.
local extra = os.getenv("HOME") .. "/.config/hypr/extra_config.lua"
local extra_file = io.open(extra)
if extra_file then
    extra_file:close()
    local loaded, extra_error = pcall(dofile, extra)
    if not loaded then
        hl.notification.create({ text = "extra_config.lua: " .. tostring(extra_error), timeout = 20000, color = colors.error })
    end
end
