{ config, ... }:
let
  # Not a wildcard 53: NetBird's own resolver already holds 100.78.44.236:53
  # (wt0) and podman's aardvark-dns 10.88.0.1:53, and 0.0.0.0:53 would collide
  # with both. So the LAN gets 53 on the LAN address only, and NetBird peers get
  # a separate port on every address (nameserver groups take a port).
  port = 5053;
  # A DHCP lease from the router, so it must be reserved there (static lease),
  # or blocky stops answering the LAN when it changes.
  lanAddress = "192.168.88.23";
in
{
  # Ad/tracker-blocking DNS for the home LAN and for NetBird peers, wherever
  # they are. The LAN side is wired up on the router (infra repo,
  # mikrotik/dns.tf): DHCP hands out the router, which forwards to blocky at
  # 192.168.88.23 (Quad9 as fallback while blocky is down) and redirects any
  # other plain DNS from the LAN to itself. The NetBird side is a nameserver
  # group in the infra repo (netbird/dns.tf): 100.78.44.236:5053, all domains,
  # for the `clients` group — home-server itself stays out, so its own lookups
  # don't depend on blocky being up. Peer names (*.netbird.cloud) are still
  # answered by each peer's NetBird resolver before anything reaches here.
  #
  # Stateless: lists are re-downloaded on start and every 4h, and queries are
  # not logged, so nothing to back up. To let something through temporarily:
  # `blocky blocking disable --duration 10m` on the box; `blocky lists refresh`
  # reloads the lists (both talk to the loopback API below).
  services.blocky = {
    enable = true;
    settings = {
      ports = {
        dns = [
          "${lanAddress}:53"
          ":${toString port}"
        ];
        http = "127.0.0.1:4000";
      };

      # DoH, so the ISP can neither see nor rewrite the lookups (it already
      # interferes at the IP level, see ./netbird.nix). The bootstrap IPs
      # resolve the DoH hostnames themselves without a chicken-and-egg lookup.
      upstreams = {
        groups.default = [
          "https://cloudflare-dns.com/dns-query"
          "https://dns.quad9.net/dns-query"
        ];
        strategy = "parallel_best";
      };
      bootstrapDns = [
        {
          upstream = "https://cloudflare-dns.com/dns-query";
          ips = [
            "1.1.1.1"
            "1.0.0.1"
          ];
        }
        {
          upstream = "https://dns.quad9.net/dns-query";
          ips = [ "9.9.9.9" ];
        }
      ];
      # The box has no IPv6 uplink; don't waste time trying it.
      connectIPVersion = "v4";

      blocking = {
        # HaGeZi Pro: ads, tracking, telemetry, malware, with few false
        # positives. The wildcard variant (`*.domain`) also blocks subdomains.
        denylists.ads = [
          "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/pro.txt"
        ];
        clientGroupsBlock.default = [ "ads" ];
        # Answer blocked names with 0.0.0.0 rather than NXDOMAIN, so apps fail
        # fast instead of retrying.
        blockType = "zeroIp";
        loading = {
          # Short enough that a failed download (below) costs hours, not a day.
          refreshPeriod = "4h";
          # Start answering before the lists finish downloading rather than
          # holding DNS hostage to GitHub. The catch: until a download
          # succeeds, nothing is blocked.
          strategy = "fast";
          # blocky starts before the network is usable (see ip_nonlocal_bind
          # below), and its 3 default attempts were spent within a second of
          # boot — leaving the LAN unfiltered until the next refresh. Keep
          # retrying in the background for ~10 minutes instead.
          downloads = {
            attempts = 20;
            cooldown = "30s";
          };
        };
      };

      # Off: by default every query (client IP, name, answer) went to the
      # journal.
      queryLog.type = "none";

      # Public DNS points git.agrshv.dev at home-server.netbird.cloud, which
      # only NetBird's resolver can answer, so upstream lookups end empty.
      # Forgejo Actions job containers resolve through blocky
      # (./forgejo-runner.nix) and need the forge for actions/checkout. Same
      # address NetBird hands out; nginx's gate admits the containers' 10.x
      # sources. LAN clients without NetBird couldn't reach it before either.
      customDNS.mapping."git.agrshv.dev" = "100.78.44.236";

      # Names only the router knows (router.lan, its static entries) and
      # reverse lookups on the LAN go to the router. NetBird clients resolve
      # everything through blocky, even at home, so without this they lose
      # router.lan — which the infra repo's mikrotik stack connects to.
      # blocky reaches the router over the LAN wherever the client is.
      conditional.mapping = {
        "lan" = "192.168.88.1";
        "88.168.192.in-addr.arpa" = "192.168.88.1";
      };

      caching = {
        minTime = "5m";
        prefetching = true;
      };
    };
  };

  # The `blocky` CLI (blocking disable, lists refresh), which the module
  # doesn't put on PATH.
  environment.systemPackages = [ config.services.blocky.package ];

  # Binding the LAN address needs it to exist, and blocky can start before
  # dhcpcd has a lease. Allowing non-local binds removes that race instead of
  # making blocky wait for network-online.
  boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;

  networking.firewall.interfaces = {
    enp4s0 = {
      allowedUDPPorts = [ 53 ];
      allowedTCPPorts = [ 53 ];
    };
    wt0 = {
      allowedUDPPorts = [ port ];
      allowedTCPPorts = [ port ];
    };
  };
}
