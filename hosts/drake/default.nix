{
  me,
  config,
  pkgs,
  inputs,
  ...
}:
{
  imports = [
    ./disko.nix
    ../common/nixos.nix
    ../common/ntfy-alerts.nix
    ../common/monitoring-agent.nix
    ./monitoring.nix
    ./nginx.nix
    ./stalwart.nix
    ./amneziawg.nix
    ./xray.nix
    ./ntfy.nix
    ./postgresql.nix
    ./restic.nix
    ./jobscout.nix
    ./wrtag-proxy.nix
    inputs.jobscout.nixosModules.default
  ];

  # Same scheme as home-server: the host decrypts only with a post-quantum age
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

  networking.hostName = "drake";

  # drake is the NetBird routing peer / exit node, so it needs IP forwarding:
  # "server" is what makes the module set net.ipv4.conf.all.forwarding and
  # net.ipv6.conf.all.forwarding. The v4 half was already on, but only as a
  # side effect of networking.nat.enable in ./amneziawg.nix — dropping
  # AmneziaWG would have silently killed exit-node routing with nothing in the
  # netbird config to explain it. The v6 half was off entirely (the nat module
  # only sets the v6 sysctls under enableIPv6, which this host doesn't set).
  #
  # Masquerading is deliberately not configured here: the NetBird client
  # installs its own NAT rules for the routes it serves, toggled per-route in
  # the dashboard — which is why networking.nat.internalInterfaces covers only
  # awg0. NB: the peer port (udp/51820) is opened in the NixOS firewall by the
  # module, but the OCI security list gates it a second time; without that
  # peers never connect directly and every flow falls back to a TURN relay.
  services.netbird.useRoutingFeatures = "server";

  time.timeZone = "UTC";

  # Login/sudo password hash, as on home-server. With mutableUsers it only
  # applies at user creation; the live box got the same password via passwd
  # right after this secret was minted. Plaintext: Bitwarden, "drake sudo".
  sops.secrets."user/hashed-password".neededForUsers = true;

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
