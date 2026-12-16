{
  lib,
  pkgs,
  ...
}:
let
  tailnet = import ./tailnet.nix;
in
{
  # security.lockKernelModules = true;

  # Distrust these roots system-wide. Names must match the certificate labels
  # in the cacert bundle exactly, and cacert's build fails on a name that isn't
  # in the store (emSign ECC Root CA - G3 was dropped upstream in nss 3.131).
  security.pki.caCertificateBlacklist = [
    "Comodo AAA Services root"
  ];

  # Shared by every host; per-host additions (extra substituters, the flake
  # registry pin) live next to the host that needs them. NB: @wheel is trusted
  # rather than just root: deploy-rs copies closures and builds on the servers
  # as the login user, and `nh` runs without sudo-ing the nix daemon calls.
  nix = {
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      trusted-users = [
        "root"
        "@wheel"
      ];
    };
    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 14d";
    };
    # Hard-link identical files in the store to reclaim space after each build.
    optimise.automatic = true;
    # Builds run in the daemon, so priority has to be set here: idle CPU and
    # IO scheduling keeps the desktop responsive while a build uses every core.
    daemonCPUSchedPolicy = "idle";
    daemonIOSchedClass = "idle";
    channel.enable = false;
  };

  # Every host has a disk swapfile (disko). zswap keeps recently swapped pages
  # compressed in RAM and writes only the coldest to disk once its pool fills,
  # so swapping stays cheap. Module defaults: zstd, zsmalloc, 25% pool, shrinker.
  boot.zswap.enable = true;

  # Every host is btrfs (disko). A monthly scrub re-reads all data against its
  # checksums, so silent corruption shows up in the journal while the other
  # copies (restic) are still good, not on the day a file is needed.
  services.btrfs.autoScrub.enable = true;

  # The tailnet, coordinated by Headscale on drake (../drake/headscale.nix,
  # flake#85). Joining is a one-off per host, with a key from drake
  # (`sudo headscale preauthkeys create …`, tagged for the servers):
  #   sudo tailscale up --login-server https://hs.agrshv.dev --auth-key <key>
  #   sudo systemctl restart tailscaled-set
  # The second line matters: `up` resets every flag it isn't given to the
  # default, undoing the host's extraSetFlags (routes, exit node, DNS) that
  # tailscaled-set applied at boot — on drake that put the box on blocky for
  # DNS and dropped its routes. Re-running the set unit restores them.
  # The node identity then lives in /var/lib/tailscale (restic on the
  # servers), so a rebuild or reboot rejoins without a key, and
  # tailscaled-set reapplies the flags on every start.
  #
  # In its default netfilter mode tailscaled accepts everything that arrives
  # on tailscale0 ahead of the NixOS firewall; what a peer may reach is the
  # Headscale policy, enforced by every node. The tailscale0 port lists in the
  # host configs are a record of what each service expects, and a backstop.
  services.tailscale = {
    enable = true;
    # udp/41641, for direct peer-to-peer connections (OCI's security list
    # opens it on drake too). Without it peers fall back to the DERP relays.
    openFirewall = true;
    # No logs to Tailscale's log.tailscale.com: nothing here is theirs.
    disableUpstreamLogging = true;
  };

  # Peer names without MagicDNS: the servers don't take the tailnet's DNS
  # (--accept-dns=false, so they never depend on blocky), and nginx/tinyproxy
  # resolve their upstreams before the tailnet is up. Same names MagicDNS
  # gives the clients.
  networking.hosts = lib.mapAttrs' (
    name: ip: lib.nameValuePair ip [ "${name}.${tailnet.baseDomain}" ]
  ) tailnet.hosts;

  # System-wide rather than home-manager, so the servers (no home-manager) get
  # the same config as the laptop. Mainly for sessions that outlive an SSH
  # connection, and for Claude Code's agent-team split panes, which need tmux.
  programs.tmux = {
    enable = true;
    terminal = "tmux-256color";
    # Windows and panes from 1, like the compositor's tags and the number row.
    baseIndex = 1;
    clock24 = true;
    # The 500ms default makes Esc lag in editors and Claude Code.
    escapeTime = 10;
    historyLimit = 50000;
    extraConfig = ''
      set -g mouse on
      set -g renumber-windows on
      # Editors and Claude Code redraw/refresh on focus changes.
      set -g focus-events on
      # Ghostty does truecolor, and modified keys like Shift+Enter (newline in
      # Claude Code) only get through with extended keys.
      set -as terminal-features ",xterm-ghostty:RGB:extkeys"
      set -s extended-keys on
    '';
  };

  # Ghostty's terminfo, which this ncurses doesn't ship yet. Over SSH from
  # Ghostty, TERM is xterm-ghostty, and without the entry tmux refuses to start
  # ("missing or unsuitable terminal") and other TUIs fall back to dumb.
  environment.systemPackages = [ pkgs.ghostty.terminfo ];

  # One confirmation before removing more than three files or recursing, for
  # every interactive shell on every host, root's included (`sudo rm` and
  # `\rm` skip it). The laptop's own shells trash instead (programs/cli.nix);
  # the servers have no trash, and a prompt is the safer habit there.
  environment.shellAliases.rm = "rm -I";

  services.openssh = {
    enable = true;
    startWhenNeeded = true;
    settings = {
      # Both, not just the first: with only PasswordAuthentication off, sshd
      # still offers keyboard-interactive, which PAM answers with the account
      # password — password logins would keep working.
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      # No host authorizes a root key: deploys log in as me.user and sudo
      # (@wheel is a trusted nix user, so remote builds work without root).
      PermitRootLogin = "no";
    };
  };

  # Hardware comes from each host's facter report (flake.nix), but not its
  # networking: facter's DHCP module sets useDHCP on every interface the report
  # lists. On the laptop that starts dhcpcd next to NetworkManager; the servers
  # already DHCP every interface by default; and a report taken with a tunnel
  # up (drake's awg0) would put DHCP on the tunnel too.
  hardware.facter.detected.dhcp.enable = false;

  # Show asterisks while typing the sudo password.
  security.sudo.extraConfig = ''
    Defaults pwfeedback
  '';

  # Hosts with a desktop may override.
  i18n.defaultLocale = lib.mkDefault "en_GB.UTF-8";
}
