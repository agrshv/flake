{
  me,
  inputs,
  pkgs,
  lib,
  config,
  ...
}:
let
  # Copies, not symlinks: the initrd only gets this path, not what links point to.
  plymouthFonts = pkgs.runCommand "plymouth-fonts" { } ''
    mkdir -p $out
    cp ${lib.escapeShellArg config.boot.plymouth.font} $out
    cp '${pkgs.jetbrains-mono}/share/fonts/truetype/JetBrainsMono[wght].ttf' $out
  '';
in
{
  imports = [
    ../common/disko.nix
    ../common/nixos.nix
    ../common/desktop.nix
    ./network-privacy.nix

    # Zenbook UM425QA (Ryzen, NVMe). nixos-hardware has no profile for this
    # model, so these are the generic AMD-laptop ones. The pstate module also
    # pulls in common-cpu-amd, and hands frequency scaling to amd_pstate in
    # active mode, which is what power-profiles-daemon drives via EPP.
    # common-pc-laptop would enable TLP, but only when no other power daemon
    # is on — power-profiles-daemon (common/desktop.nix) keeps it off.
    inputs.nixos-hardware.nixosModules.common-cpu-amd-pstate
    inputs.nixos-hardware.nixosModules.common-pc-laptop
    inputs.nixos-hardware.nixosModules.common-pc-laptop-ssd
  ];

  # Pinned so an install can't land on the Ventoy stick it was booted from.
  disko.devices.disk.main.device = "/dev/disk/by-id/nvme-SAMSUNG_MZVLQ512HALU-00000_S4Y4NS0R633464";

  boot = {
    kernelPackages = pkgs.linuxPackages_latest;
    initrd = {
      luks.devices."cryptroot" = {
        device = "/dev/disk/by-partlabel/disk-main-luks";
        allowDiscards = true;
        # Try the TPM first; with nothing enrolled this falls straight through
        # to the passphrase. Enrolled with a PIN, bound to PCR 7 (Secure Boot
        # state, own keys):
        #   systemd-cryptenroll /dev/disk/by-partlabel/disk-main-luks \
        #     --tpm2-device=auto --tpm2-pcrs=7 --tpm2-with-pin=yes
        # A firmware or dbx update changes PCR 7: boot then asks for the
        # passphrase once — re-enroll with --wipe-slot=tpm2 added. Always keep
        # a typed fallback slot (passphrase or recovery key): it is the way in
        # after that, or with a dead TPM.
        crypttabExtraOpts = [ "tpm2-device=auto" ];
      };
    };
    loader = {
      efi.canTouchEfiVariables = true;
      limine = {
        enable = true;
        # Each generation keeps its own kernel and initrd on the 1 GiB ESP;
        # GC normally prunes them, this caps it if GC ever stops running.
        maxGenerations = 10;
        secureBoot = {
          enable = true;
          # Without this the very first bootloader install aborts: signing needs
          # /var/lib/sbctl, which only exists once keys have been made. Enrolling
          # them is still manual (firmware Setup Mode) — see INSTALL.md.
          autoGenerateKeys = true;
        };
      };
    };
    plymouth = {
      # Off while bootvine (below) owns the boot console: the splash would sit
      # on top of its job tree. Flip back to true to return to the spinner.
      enable = false;
      # Plymouth's own spinner, with the NixOS snowflake as its watermark
      # (the module links `logo` there). glow was a "Bizcom" corporate demo.
      theme = "spinner";
      # The default 48px snowflake is a speck on the laptop panel.
      logo = "${pkgs.nixos-icons}/share/icons/hicolor/128x128/apps/nix-snowflake-white.png";
      # Same UI font as noctalia and the greeter (hosts/common/desktop.nix).
      # The variable font renders at its default (Regular) weight.
      font = "${pkgs.inter}/share/fonts/truetype/InterVariable.ttf";
    };
    # The module puts only `font` in the initrd's /etc/plymouth/fonts, which is
    # also all the fontconfig there can see. Two problems with that:
    # - plymouthd outlives switch-root and keeps that fontconfig, but the
    #   stage-2 /etc has no plymouth/fonts, so text pango lays out after it
    #   (the systemd lines behind Escape) can't open a font file and draws
    #   tofu boxes. environment.etc below puts the same files back there.
    # - The console view asks for "monospace", which with Inter alone falls
    #   back to proportional Inter. JetBrains Mono (the terminal font) fills it.
    initrd.systemd.contents."/etc/plymouth/fonts" = lib.mkIf config.boot.plymouth.enable {
      source = lib.mkForce plymouthFonts;
    };
  };
  environment.etc."plymouth/fonts" = lib.mkIf config.boot.plymouth.enable {
    source = plymouthFonts;
  };

  # Live tree of systemd jobs on the console during boot and shutdown, from the
  # initrd through to the greeter.
  services.bootvine.enable = true;

  hardware.i2c.enable = true;

  # Firmware updates from LVFS (`fwupdmgr refresh && fwupdmgr update`): little
  # from ASUS itself, but the NVMe drive and UEFI revocation lists (dbx) land
  # there.
  services.fwupd.enable = true;

  hardware.enableRedistributableFirmware = true;
  hardware.bluetooth = {
    enable = true;
    # Off until needed; turn it on from noctalia's bluetooth widget.
    powerOnBoot = false;
  };
  services.blueman.enable = true;
  # Keep blueman-manager and its daemon, but not the tray applet: noctalia's
  # bluetooth widget already covers it. The package ships an XDG autostart
  # entry that systemd's generator starts at login; a same-named user entry
  # with Hidden=true overrides it per the XDG autostart spec.
  home-manager.users.${me.user}.xdg.configFile."autostart/blueman.desktop".text = ''
    [Desktop Entry]
    Type=Application
    Name=Blueman Applet
    Exec=blueman-applet
    Hidden=true
  '';

  networking.hostName = "swift";

  # The claude.ai org pushes managed settings that point Claude Code's OTel
  # exporters at this host; managed env can't be overridden locally, so the
  # endpoint is sunk to loopback (instant connection refused, no hang on exit).
  networking.extraHosts = "127.0.0.1 metrics.dev.cloud.aviata.team";

  # This host *uses* an exit node (drake, see hosts/drake/default.nix) rather
  # than being one: opt-in, `tailscale set --exit-node=drake` (and
  # `--exit-node=` to stop). While it's on, DNS goes through drake rather than
  # blocky. "client" relaxes networking.firewall.checkReversePath from strict
  # to loose: with the default route pointed at tailscale0, replies come back
  # over an interface the reverse-path lookup doesn't expect, and strict
  # rpfilter drops them — the tunnel comes up and then no traffic flows.
  # --accept-routes: drake's routes to MusicBrainz and the Internet Archive.
  # DNS is the tailnet's (MagicDNS, then blocky), the default.
  services.tailscale = {
    useRoutingFeatures = "client";
    extraSetFlags = [ "--accept-routes" ];
  };

  users.users.${me.user}.extraGroups = [ "i2c" ];

  environment.systemPackages = with pkgs; [
    brightnessctl
    ddcutil
  ];

  system.stateVersion = "25.11";
}
