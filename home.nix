{
  me,
  config,
  lib,
  inputs,
  pkgs,
  pkgs-unstable,
  ...
}:
{
  imports = [
    ./programs/anki.nix
    ./programs/atuin.nix
    ./programs/bash.nix
    ./programs/bitwarden.nix
    ./programs/claude-code.nix
    ./programs/cli.nix
    ./programs/direnv.nix
    ./programs/eza.nix
    ./programs/firefox.nix
    ./programs/fish.nix
    ./programs/ghostty.nix
    ./programs/git.nix
    ./programs/luciole.nix
    ./programs/neovim.nix
    ./programs/nh.nix
    ./programs/niri.nix
    ./programs/noctalia.nix
    ./programs/remmina.nix
    ./programs/ssh.nix
    ./programs/starship.nix
    ./programs/tasks.nix
    ./programs/udiskie.nix
    ./programs/vesktop.nix
    ./programs/xdg.nix
    ./programs/zed.nix
  ];

  sops.age.keyFile = "${config.home.homeDirectory}/.config/sops/age/keys.txt";

  # egov.kz signing agent (ncalayer input in flake.nix): installs the app,
  # trusts the NCA roots in the browser NSS DBs and autostarts it with the
  # session. Hardware tokens also need services.pcscd (hosts/common/desktop.nix).
  services.ncalayer.enable = true;
  # Upstream starts it from default.target with Wants=graphical-session.target,
  # which brings the session target up with the user manager, before any
  # compositor has exported WAYLAND_DISPLAY; everything ordered after it
  # (kdeconnect, noctalia) then starts without a display. Start it from the
  # session target instead, like the other session services.
  systemd.user.services.ncalayer = {
    Unit.Wants = lib.mkForce [ ];
    Install.WantedBy = lib.mkForce [ "graphical-session.target" ];
  };

  home = {
    username = me.user;
    homeDirectory = "/home/${me.user}";

    shell = {
      enableBashIntegration = true;
      enableFishIntegration = true;
    };

    pointerCursor = {
      enable = true;
      package = pkgs.phinger-cursors;
      name = "phinger-cursors-dark";
      size = 32;
      gtk.enable = true;
      x11.enable = true;
    };

    # User avatar (noctalia greeter/lockscreen read ~/.face): the GitHub
    # avatar of github.com/agrshv, pinned by hash — changing the avatar on
    # GitHub requires updating the hash here.
    file.".face".source = pkgs.fetchurl {
      url = "https://avatars.githubusercontent.com/u/40725053?v=4";
      hash = "sha256-9mz8WVgEs1vUe0X7v9wNrV4GS3/5gC5H7n8IDCYw4B0=";
    };

    packages = with pkgs; [
      pkgs-unstable.telegram-desktop
      teams-for-linux
      dig
      gh # upstream contributions on GitHub only
      tea # the home Forgejo (git.agrshv.dev): PRs, issues, CI logs, `tea api`
      ouch
      btop
      wl-clipboard
      pkgs-unstable.fluxcd
      # Kubernetes TUI — see the sofka input in flake.nix.
      inputs.sofka.packages.${pkgs.stdenv.hostPlatform.system}.default
    ];
  };

  # Light/dark is noctalia's call (theme.mode in programs/noctalia.nix): it
  # writes org.gnome.desktop.interface color-scheme itself after every theme
  # apply, so pinning gtk-application-prefer-dark-theme here only fought it —
  # GTK3 read the pin while GTK4 followed whichever of the two wrote last.
  # home-manager still owns settings.ini; noctalia's gtk templates write
  # noctalia.css and import it from gtk.css, which nothing here manages.
  gtk.enable = true;

  # NetworkManager secret agent: bridges agent-owned VPN secrets (password-flags=1)
  # from gnome-keyring to NetworkManager. Noctalia provides a network UI but no
  # secret agent, so VPN connections fail silently ("No agents were available")
  # without this. Runs headless (no --indicator) so no tray icon appears.
  services.network-manager-applet.enable = true;

  # Qt apps (Telegram, Anki, KDE Connect) take noctalia's palette through
  # qt5ct/qt6ct: noctalia's `qt` template (programs/noctalia.nix) renders
  # qt{5,6}ct/colors/noctalia.conf from the wallpaper, and the settings below
  # select it. Fusion, because it draws with that palette; Kvantum paints its
  # own SVG theme colours and ignored it. qtct is also the platform theme,
  # so standard_dialogs sends QFileDialog to the FileChooser portal (luciole)
  # instead of Qt's own widget dialog. Apps read the palette at startup.
  #
  # No qt.style.name: QT_STYLE_OVERRIDE would override qtct's style.
  #
  # The qt6ct plugin comes from stable nixpkgs but loads into Telegram from
  # unstable; both use the same qtbase today. If Qt apps lose the theme after
  # a flake update, a qtbase mismatch between the two is the first suspect.
  qt =
    let
      for = qtct: {
        Appearance = {
          style = "Fusion";
          custom_palette = true;
          color_scheme_path = "${config.xdg.configHome}/${qtct}/colors/noctalia.conf";
          standard_dialogs = "xdgdesktopportal";
        };
      };
    in
    {
      enable = true;
      platformTheme.name = "qtct";
      qt5ctSettings = for "qt5ct";
      qt6ctSettings = for "qt6ct";
    };

  # This value determines the Home Manager release that your
  # configuration is compatible with.
  home.stateVersion = "25.11";

  # Let Home Manager install and manage itself.
  programs.home-manager.enable = true;
}
