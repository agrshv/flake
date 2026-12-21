{
  me,
  config,
  inputs,
  pkgs,
  ...
}:
{
  imports = [
    ../common/disko.nix
    ../common/nixos.nix
    ../common/ntfy-alerts.nix
    ../common/monitoring-agent.nix
    ./metrics.nix

    # AMD box on a SATA SSD. Both of these only pin what NixOS already
    # defaults to here (microcode updates, weekly fstrim) — they are in for
    # the same reason the laptop has them: upstream additions for this class
    # of hardware land automatically. amd_pstate is deliberately not enabled:
    # it is a kernel param, so it would need a reboot, and this box asks for
    # the LUKS passphrase on the way up.
    inputs.nixos-hardware.nixosModules.common-cpu-amd
    inputs.nixos-hardware.nixosModules.common-pc-ssd

    ./albums-1001.nix
    ./arr.nix
    ./atuin.nix
    ./authelia.nix
    ./blocky.nix
    ./bulwark.nix
    ./changedetection.nix
    ./forgejo.nix
    ./forgejo-runner.nix
    ./home-assistant.nix
    ./zigbee2mqtt.nix
    ./harmonia.nix
    ./hardening.nix
    ./dufs.nix
    ./firefly-iii.nix
    ./immich.nix
    ./jellyfin.nix
    ./kavita.nix
    ./miniflux.nix
    ./navidrome.nix
    ./tailscale.nix
    ./nginx.nix
    ./paperless.nix
    ./postgresql.nix
    ./qbittorrent.nix
    ./quartz.nix
    ./redis.nix
    ./renovate.nix
    ./restic.nix
    ./router-backup.nix
    ./searx.nix
    ./seerr.nix
    ./slskd.nix
    ./vaultwarden.nix
    ./wrtag.nix
  ];

  # facter's AMD module adds amd_pstate=active on any bare-metal AMD box and has
  # no switch of its own; drop the module to keep amd_pstate off (see above).
  disabledModules = [ "hardware/facter/amd-cpu.nix" ];

  disko.devices.disk.main.device = "/dev/disk/by-id/ata-Apacer_AST280_480GB_0E4080B001124";

  # magpie decrypts with its own key, so no human identity has to live on
  # the box: a post-quantum age key generated on it (`age-keygen -pq`, see
  # .sops.yaml). sops-nix fails if keyFile is missing; /var/lib/sops-nix is in
  # the restic set so it survives a rebuild.
  sops = {
    defaultSopsFile = ../../secrets/magpie.yaml;
    age.keyFile = "/var/lib/sops-nix/key.txt";
    # sops-nix imports the SSH host keys by default (ed25519 as age, RSA as
    # GPG). Neither is a recipient any more: off, so a re-added classical
    # recipient fails loudly instead of quietly working.
    age.sshKeyPaths = [ ];
    gnupg.sshKeyPaths = [ ];
  };

  # Unit failures here are alerted from drake: node_exporter's systemd
  # collector, the UnitFailed rule and Alertmanager (../drake/monitoring.nix).
  # If drake itself is down, healthchecks.io notices. No direct handler.
  ntfyAlerts.enable = false;

  # NTFY_TOKEN=<token> for the services' own notifications (not alerts):
  # ./paperless.nix and ./albums-1001.nix publish to drake's ntfy with it. The
  # token is the `home-server` publisher's, write-only to `documents` and
  # `albums` (../drake/ntfy.nix).
  sops.secrets."ntfy/env" = { };

  nixpkgs.config.allowUnfree = true;

  boot = {
    initrd = {
      luks.devices."cryptroot" = {
        device = "/dev/disk/by-partlabel/disk-main-luks";
        allowDiscards = true;
      };
    };
    loader = {
      efi.canTouchEfiVariables = true;
      limine = {
        enable = true;
        secureBoot = {
          enable = true;
          autoGenerateKeys = true;
          autoEnrollKeys.enable = true;
        };
      };
    };
  };

  hardware.enableRedistributableFirmware = true;

  # VAAPI hardware transcoding for Jellyfin on the Ryzen 5 4600G (Vega 7 iGPU).
  # Mesa's radeonsi provides the VAAPI driver; the render node is /dev/dri/renderD128.
  hardware.graphics = {
    enable = true;
    extraPackages = with pkgs; [
      libva-utils # provides `vainfo` to verify the driver from the CLI
    ];
  };

  networking = {
    hostName = "magpie";
  };

  time.timeZone = "Asia/Almaty";

  # The login/sudo password hash, decrypted with the host key before user
  # creation (neededForUsers → lands under /run/secrets-for-users). With
  # mutableUsers (the default) it only applies when the user is *created*, i.e.
  # on a fresh install — a live host keeps whatever `passwd` last set. One
  # password for every host: the hash is in secrets/users.yaml (shared with
  # drake), the plaintext in Bitwarden ("agrshv login"); after a change, run
  # `passwd` on each host too. deploy-rs asks for it (interactiveSudo) on
  # every deploy. NB: a reinstall must restore /var/lib/sops-nix first or no
  # sops secret decrypts, this one included — the user is then created
  # passwordless (SSH key still works; fix with a root console + `passwd`).
  sops.secrets."user/hashed-password" = {
    sopsFile = ../../secrets/users.yaml;
    neededForUsers = true;
  };

  users.users.${me.user} = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
    ];
    hashedPasswordFile = config.sops.secrets."user/hashed-password".path;
    openssh.authorizedKeys.keys = [
      me.sshKey
    ];
  };

  environment.systemPackages = with pkgs; [
    vim
    git
    btop
  ];

  system.stateVersion = "25.11";
}
