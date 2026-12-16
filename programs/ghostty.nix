{ pkgs, pkgs-unstable, ... }:

{
  programs.ghostty = {
    enable = true;
    package = pkgs-unstable.ghostty;
    settings = {
      # noctalia writes the palette to ~/.config/ghostty/themes/noctalia and
      # its apply hook then points the config at it — except this config is a
      # read-only store symlink, so the pointer is set here instead. The hook
      # sees it is already correct and leaves the file alone.
      theme = "noctalia";
      # Colour the tab/title bar from that theme rather than from GTK. GTK reads
      # noctalia's gtk.css only at startup, and one long-lived ghostty process
      # serves every window, so the bar kept a stale palette; the theme file is
      # reloaded live on every palette change.
      window-theme = "ghostty";
      # Ghostty binds ctrl+enter to toggle_fullscreen on Linux by default;
      # unbind it so the key reaches the app (e.g. Claude Code) instead.
      keybind = [ "ctrl+enter=unbind" ];
      # Selecting copies to the regular clipboard (Ctrl+V), not only the
      # primary selection, which niri has off (programs/niri.nix).
      copy-on-select = "clipboard";
      # Cursor warp smear. A time-driven background shader (the old snowfall)
      # makes ghostty redraw every frame even when idle, burning GPU/battery;
      # this one only animates briefly when the cursor moves.
      custom-shader = toString (
        pkgs.fetchurl {
          url = "https://raw.githubusercontent.com/sahaj-b/ghostty-cursor-shaders/9ad9158a93c0de0c045e1c6b27df37da698bc8af/ghostty/cursor_warp.glsl";
          sha256 = "1ysibm611rmxwj22qx4zdpg96zgzcb8173s0gsh91s6f6zsp37sq";
        }
      );
    };
  };
}
