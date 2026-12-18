{
  pkgs,
  pkgs-unstable,
  lib,
  ...
}:

let
  ghostty = lib.getExe pkgs-unstable.ghostty; # same package as programs/ghostty.nix

  # When the Lenovo is unplugged niri appends its workspaces after the laptop's;
  # pull them to the front instead, so they stay on Mod+1/2 there too. Fires on
  # every workspace change but only acts while `terminal` shares an output with
  # `chat`, and moves are by name, so it settles after one pass. niri itself
  # comes from PATH so its IPC matches the running compositor.
  lenovoWorkspacesFirst = pkgs.writeShellApplication {
    name = "niri-lenovo-workspaces-first";
    runtimeInputs = [ pkgs.jq ];
    text = ''
      niri msg --json event-stream | while read -r event; do
        if jq -e '
          .WorkspacesChanged.workspaces // empty
          | (map(select(.name == "chat"))[0].output) as $laptop
          | map(select(.output == $laptop))
          | select(any(.name == "terminal"))
          | (map(select(.name == "terminal"))[0].idx != 1)
            or (map(select(.name == "browser"))[0].idx != 2)
          | select(.)
        ' <<<"$event" >/dev/null; then
          niri msg action move-workspace-to-index --reference terminal 1
          niri msg action move-workspace-to-index --reference browser 2
        fi
      done
    '';
  };

  config = ''
    input {
        warp-mouse-to-focus
        focus-follows-mouse
        keyboard {
            xkb {
                layout "us,ru"
                // Caps Lock switches us/ru (Shift+Caps is the real Caps
                // Lock). No grp_led:caps: noctalia's lock-key toast reads
                // the Caps LED, so it would announce Caps Lock on every
                // layout switch.
                options "grp:caps_toggle"
            }
            repeat-delay 300
            repeat-rate 50
        }
        touchpad {
            tap
            natural-scroll
            // Ignore the touchpad while typing (niri leaves libinput's dwt off
            // unless asked).
            dwt
        }
        mouse {
            accel-profile "flat"
        }
    }

    // One clipboard: no primary selection, so middle-click doesn't paste.
    // Ghostty copies selections to the regular clipboard instead
    // (programs/ghostty.nix).
    clipboard {
        disable-primary
    }

    output "DP-2" {
        mode "1920x1080@239.757"
        variable-refresh-rate
    }
    output "HDMI-A-1" {
        mode "2560x1440@99.946"
        position x=0 y=0
    }
    output "eDP-1" {
        position x=0 y=1440
        scale 1
    }

    // Pinned to their monitors and listed first there in declaration order,
    // so Mod+1..4 reach them by index. Matched by model rather than connector
    // so the Lenovo keeps its workspaces on any port.
    workspace "terminal" { open-on-output "Lenovo Group Limited N27q UT33383Y"; }
    workspace "browser" { open-on-output "Lenovo Group Limited N27q UT33383Y"; }
    workspace "chat" { open-on-output "eDP-1"; }
    workspace "telegram" { open-on-output "eDP-1"; }

    // niri runs as a systemd user service (niri-session) and puts everything
    // it spawns in its own transient scope, so systemd-oomd kills only the
    // offending app, never the compositor with it. noctalia starts from its
    // own service, so it isn't here.
    spawn-at-startup "${ghostty}"
    spawn-at-startup "firefox"
    spawn-at-startup "vesktop"
    spawn-at-startup "Telegram"
    spawn-at-startup "${lib.getExe lenovoWorkspacesFirst}"

    layout {
        gaps 8
        // Colours come from noctalia.kdl, included at the end.
        focus-ring {
            width 2
        }
    }

    prefer-no-csd
    hotkey-overlay {
        skip-at-startup
    }

    binds {
        Mod+Return { spawn "${ghostty}"; }
        Mod+Shift+Q { close-window; }

        Mod+Escape { spawn "noctalia" "msg" "session" "lock"; }
        Mod+D { spawn "noctalia" "msg" "panel-toggle" "launcher"; }
        Mod+S { spawn "noctalia" "msg" "panel-toggle" "control-center"; }
        Mod+Comma { spawn "noctalia" "msg" "settings-toggle"; }

        // Noctalia's window switcher (shell.window_switcher in
        // programs/noctalia.nix); held while Alt is down. No Alt+Shift+Tab
        // reverse bind: Alt+Shift is the xkb layout toggle.
        Alt+Tab { spawn "noctalia" "msg" "window-switcher" "hold"; }
        Mod+O repeat=false { toggle-overview; }
        Mod+Shift+Slash { show-hotkey-overlay; }

        Mod+Shift+S { spawn "noctalia" "msg" "screenshot-region"; }
        // Whole output / focused window, niri's own (no annotation step):
        // copied and saved to its default ~/Pictures/Screenshots.
        Print { screenshot-screen; }
        Alt+Print { screenshot-window; }
        // Start/stop noctalia's screen_recorder plugin (programs/noctalia.nix).
        Mod+Shift+R { spawn "noctalia" "msg" "plugin" "noctalia/screen_recorder:service" "all" "toggle"; }

        XF86AudioRaiseVolume allow-when-locked=true { spawn "noctalia" "msg" "volume-up"; }
        XF86AudioLowerVolume allow-when-locked=true { spawn "noctalia" "msg" "volume-down"; }
        XF86AudioMute allow-when-locked=true { spawn "noctalia" "msg" "volume-mute"; }
        XF86MonBrightnessUp allow-when-locked=true { spawn "noctalia" "msg" "brightness-up"; }
        XF86MonBrightnessDown allow-when-locked=true { spawn "noctalia" "msg" "brightness-down"; }
        XF86AudioMicMute allow-when-locked=true { spawn "noctalia" "msg" "mic-mute"; }
        XF86AudioPlay allow-when-locked=true { spawn "noctalia" "msg" "media" "toggle"; }
        XF86AudioPause allow-when-locked=true { spawn "noctalia" "msg" "media" "toggle"; }
        XF86AudioNext allow-when-locked=true { spawn "noctalia" "msg" "media" "next"; }
        XF86AudioPrev allow-when-locked=true { spawn "noctalia" "msg" "media" "previous"; }

        // At the edge of a workspace focus and columns carry on to the
        // neighbouring monitor (the Lenovo above the laptop, DP-2 beside).
        Mod+Left  { focus-column-or-monitor-left; }
        Mod+Right { focus-column-or-monitor-right; }
        Mod+Up    { focus-window-or-monitor-up; }
        Mod+Down  { focus-window-or-monitor-down; }

        Mod+Shift+Left  { move-column-left-or-to-monitor-left; }
        Mod+Shift+Right { move-column-right-or-to-monitor-right; }
        Mod+Shift+Up    { move-window-up; }
        Mod+Shift+Down  { move-window-down; }
        // Up/down move within the column, so monitors get their own chord.
        Mod+Ctrl+Up    { move-column-to-monitor-up; }
        Mod+Ctrl+Down  { move-column-to-monitor-down; }
        Mod+Ctrl+Left  { move-column-to-monitor-left; }
        Mod+Ctrl+Right { move-column-to-monitor-right; }

        // Stack the focused window into the neighbouring column / pull it
        // out, and show a column's windows as tabs.
        Mod+BracketLeft  { consume-or-expel-window-left; }
        Mod+BracketRight { consume-or-expel-window-right; }
        Mod+W { toggle-column-tabbed-display; }

        Mod+1 { focus-workspace 1; }
        Mod+2 { focus-workspace 2; }
        Mod+3 { focus-workspace 3; }
        Mod+4 { focus-workspace 4; }
        Mod+5 { focus-workspace 5; }
        Mod+Shift+1 { move-column-to-workspace 1; }
        Mod+Shift+2 { move-column-to-workspace 2; }
        Mod+Shift+3 { move-column-to-workspace 3; }
        Mod+Shift+4 { move-column-to-workspace 4; }
        Mod+Shift+5 { move-column-to-workspace 5; }

        Mod+WheelScrollUp   cooldown-ms=150 { focus-workspace-up; }
        Mod+WheelScrollDown cooldown-ms=150 { focus-workspace-down; }
        Mod+Shift+WheelScrollUp   cooldown-ms=150 { move-column-to-workspace-up; }
        Mod+Shift+WheelScrollDown cooldown-ms=150 { move-column-to-workspace-down; }

        Mod+F { fullscreen-window; }
        Mod+Space { toggle-window-floating; }
        Mod+R { switch-preset-column-width; }
        Mod+M { maximize-column; }
        Mod+C { center-column; }
        Mod+Minus { set-column-width "-10%"; }
        Mod+Equal { set-column-width "+10%"; }

        Mod+Shift+E { quit; }
    }

    window-rule {
      // Rounded corners for a modern look.
      geometry-corner-radius 20

      // Clips window contents to the rounded corner boundaries.
      clip-to-geometry true

      // Apps: blur them all without xray so it looks more realistic.
      background-effect {
        blur true
        xray false
      }
    }

    // Only for the session's first minute (at-startup), so a terminal opened
    // later with Mod+Return still lands on the focused workspace (at its usual
    // width; only the startup windows open full-width).
    window-rule {
      match app-id=r#"^com\.mitchellh\.ghostty$"# at-startup=true
      open-on-workspace "terminal"
      default-column-width { proportion 1.0; }
    }
    window-rule {
      match app-id="^firefox$" at-startup=true
      open-on-workspace "browser"
      default-column-width { proportion 1.0; }
    }
    window-rule {
      match app-id="^vesktop$" at-startup=true
      open-on-workspace "chat"
      default-column-width { proportion 1.0; }
    }
    window-rule {
      match app-id=r#"^org\.telegram\.desktop$"# at-startup=true
      open-on-workspace "telegram"
      default-column-width { proportion 1.0; }
    }

    window-rule {
      match app-id="dev.noctalia.Noctalia.Settings"
      open-floating true
      default-column-width { fixed 1080; }
      default-window-height { fixed 920; }
    }

    // Luciole's Open/Save dialogs (the FileChooser portal) float over the app
    // that asked, like any other dialog.
    window-rule {
      match app-id="dev.noctalia.luciole-chooser"
      open-floating true
    }

    // Noctalia's translucent surfaces: no xray, so the blur shows what is
    // really behind them. Noctalia publishes its blur regions itself through
    // ext-background-effect.
    layer-rule {
      match namespace="^noctalia-(bar-[^\"]+|notification|dock|panel|attached-panel|osd)$"
      background-effect {
        xray false
      }
    }
    // The Alt+Tab switcher publishes no blur region, so ask for one.
    layer-rule {
      match namespace="^noctalia-window-switcher$"
      background-effect {
        blur true
        xray false
      }
    }

    debug {
      // Allows notification actions and window activation from Noctalia.
      honor-xdg-activation-with-invalid-serial
    }
  '';

  # Focus ring, border, tab indicator and window-switcher highlight in the
  # noctalia palette, written by its `niri` template (programs/noctalia.nix).
  # Last, so it wins over anything above. optional: on a fresh login niri
  # starts before noctalia has rendered the file. The template's apply hook
  # sees this line and leaves the read-only config alone.
  theme = ''

    include optional=true "noctalia.kdl"
  '';
in
{
  # The compositor, session and portals come from the NixOS module
  # (hosts/common/desktop.nix); niri has no home-manager module, so the
  # config is written directly.
  home.packages = [
    pkgs.grim
    pkgs.slurp
    pkgs.xwayland-satellite
  ];

  xdg.configFile."niri/config.kdl".text = config + theme;

  # `niri validate` on everything but the runtime theme include, so a typo
  # fails the build instead of a login. The marker only pulls the check into
  # the generation.
  xdg.configFile."niri/.validated".source =
    pkgs.runCommand "niri-config-validated" { nativeBuildInputs = [ pkgs.niri ]; }
      ''
        niri validate -c ${pkgs.writeText "config.kdl" config}
        touch $out
      '';
}
