{
  # The tailscale client itself is in ../common/nixos.nix; this is magpie's
  # part of it. Joined once by hand with a tag:server key (see there); the
  # identity in /var/lib/tailscale carries it across rebuilds and reboots.
  # The nginx country gate trusts the tailnet (see ./nginx.nix), so a client
  # that is logged out also costs you that access path.
  services.tailscale = {
    # archive.org is blocked here at the IP level, which breaks wrtag's cover
    # downloads: the Cover Art Archive API answers, but redirects the images
    # to archive.org hosts. drake routes the Archive's blocks (and
    # MusicBrainz) for the tailnet (../common/tailnet.nix), and
    # --accept-routes sends this host's traffic to them out through drake.
    #
    # "client" relaxes the reverse-path filter from strict to loose; without
    # it, replies arrive on tailscale0 for addresses the kernel expects on the
    # uplink, and strict rpfilter drops them — the route installs but nothing
    # gets through. Same reason as swift, which can use drake as an exit node.
    useRoutingFeatures = "client";
    extraSetFlags = [
      "--accept-routes"
      # magpie keeps its own resolver: it *is* the tailnet's DNS (blocky), and
      # its own lookups shouldn't depend on it. Peers come from /etc/hosts.
      "--accept-dns=false"
    ];
  };
}
