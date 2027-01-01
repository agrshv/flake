{
  me,
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  tailnet = import ../common/tailnet.nix;
in
{
  imports = [
    ./disko.nix
    ../common/nixos.nix
    ../common/ntfy-alerts.nix
    ../common/monitoring-agent.nix
    ./monitoring.nix
    ./nginx.nix
    ./stalwart.nix
    ./ntfy.nix
    ./postgresql.nix
    ./restic.nix
    ./jobscout.nix
    ./wrtag-proxy.nix
    ./headscale.nix
    ./factorio.nix
    inputs.jobscout.nixosModules.default
  ];

  # Same scheme as magpie: the host decrypts only with a post-quantum age
  # key generated on the box (`age-keygen -pq`, see .sops.yaml). sops-nix fails
  # if keyFile is missing, so carry it across a reinstall (--extra-files,
  # INSTALL.md) or generate a new one and re-add its recipient.
  sops = {
    defaultSopsFile = ../../secrets/drake.yaml;
    age.keyFile = "/var/lib/sops-nix/key.txt";
    # sops-nix imports the SSH host keys by default (ed25519 as age, RSA as
    # GPG). Neither is a recipient any more: off, so a re-added classical
    # recipient fails loudly instead of quietly working.
    age.sshKeyPaths = [ ];
    gnupg.sshKeyPaths = [ ];
  };

  # OCI's virtual console counts as a monitor in the facter report; there's no
  # use for Mesa on a headless VM.
  hardware.facter.detected.graphics.enable = false;

  boot.loader = {
    efi.canTouchEfiVariables = true;
    systemd-boot = {
      enable = true;
      configurationLimit = 10;
    };
  };

  # OCI's "Console Connection" (the break-glass path if a deploy goes wrong)
  # attaches to the serial port; keep it as the primary console.
  boot.kernelParams = [
    "console=tty1"
    "console=ttyAMA0,115200"
  ];

  # Unfree, and exactly these: Stalwart (the SEL licence) and the game server.
  nixpkgs.config.allowUnfreePredicate =
    pkg:
    builtins.elem (lib.getName pkg) [
      "stalwart-bin"
      "factorio-headless"
    ];

  networking.hostName = "drake";

  # drake is the tailnet's exit node and the subnet router for the networks
  # the home ISP interferes with (../common/tailnet.nix), so it needs IP
  # forwarding: "server" is what makes the module set
  # net.ipv4.conf.all.forwarding and net.ipv6.conf.all.forwarding. Nothing
  # else on the box turns forwarding on, so this line is what keeps routing
  # alive.
  #
  # Masquerading is deliberately not configured here: tailscaled SNATs what it
  # forwards for the exit node and subnet routes itself, so there is no
  # networking.nat on drake at all. Headscale's policy approves both
  # advertisements on its own (autoApprovers, ./headscale.nix). NB: the peer
  # port (udp/41641) is opened in the NixOS firewall by the module, but the
  # OCI security list gates it a second time; without that peers never
  # connect directly and every flow falls back to a DERP relay.
  #
  # --accept-dns=false: drake keeps its own resolver (mail needs DNS that
  # doesn't depend on blocky at home) and knows the peers from /etc/hosts
  # (../common/nixos.nix).
  services.tailscale = {
    useRoutingFeatures = "server";
    extraSetFlags = [
      "--advertise-exit-node"
      "--advertise-routes=${lib.concatStringsSep "," (lib.attrValues tailnet.routes)}"
      "--accept-dns=false"
    ];
  };

  # SSH only over the tailnet: deploys reach drake by its MagicDNS name, and
  # the OCI security list has no tcp/22 either (agrshv/infra oci/network.tf,
  # which also documents the break-glass). The serial console is the last
  # resort (INSTALL.md).
  services.openssh.openFirewall = false;
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 22 ];

  time.timeZone = "UTC";

  # Login/sudo password hash, shared with magpie (secrets/users.yaml, see
  # ../magpie/default.nix). With mutableUsers it only applies at user
  # creation; the live box gets it via `passwd`. Plaintext: Bitwarden,
  # "agrshv login".
  sops.secrets."user/hashed-password" = {
    sopsFile = ../../secrets/users.yaml;
    neededForUsers = true;
  };

  users.users.${me.user} = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    hashedPasswordFile = config.sops.secrets."user/hashed-password".path;
    openssh.authorizedKeys.keys = [ me.sshKey ];
  };

  environment.systemPackages = with pkgs; [
    vim
    git
    btop
  ];

  system.stateVersion = "26.05";
}
