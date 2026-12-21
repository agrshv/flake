{ config, ... }:
let
  # Not a wildcard 53: podman's aardvark-dns holds 10.88.0.1:53, and
  # 0.0.0.0:53 would collide with it. So blocky binds the addresses it serves:
  # the LAN one, and the tailnet one (Tailscale's DNS settings take no port).
  # A DHCP lease from the router, so it must be reserved there (static lease),
  # or blocky stops answering the LAN when it changes.
  lanAddress = "192.168.88.23";
  tailnetAddress = (import ../common/tailnet.nix).hosts.magpie;
in
{
  # Ad/tracker-blocking DNS for the home LAN and for tailnet clients, wherever
  # they are. The LAN side is wired up on the router (infra repo,
  # mikrotik/dns.tf): DHCP hands out the router, which forwards to blocky at
  # 192.168.88.23 (Quad9 as fallback while blocky is down) and redirects any
  # other plain DNS from the LAN to itself. The tailnet side is Headscale's
  # global nameserver (../drake/headscale.nix): swift and the phone (both profiles)
  # send everything MagicDNS doesn't answer itself (*.ts.agrshv.dev, the
  # agrshv.dev service names) here. The servers don't take the tailnet's DNS
  # (--accept-dns=false), so their own lookups don't depend on blocky. There
  # is no fallback: with blocky down, tailnet clients have no DNS (a public
  # resolver next to it would race it and answer half the queries
  # unfiltered).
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
          "${tailnetAddress}:53"
        ];
        http = "127.0.0.1:4000";
      };

      # DoH, so the ISP can neither see nor rewrite the lookups (it already
      # interferes at the IP level, see ./tailscale.nix). The bootstrap IPs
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

      # Forgejo Actions job containers resolve through blocky
      # (./forgejo-runner.nix) and need the forge for actions/checkout, so
      # answer it here rather than trusting public DNS for it. magpie's own
      # tailnet address, the one MagicDNS hands out; nginx's gate admits the
      # containers' 10.x sources. LAN clients without tailscale couldn't reach
      # it before either.
      customDNS.mapping."git.agrshv.dev" = tailnetAddress;

      # Names only the router knows (router.lan, its static entries) and
      # reverse lookups on the LAN go to the router. Tailnet clients resolve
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

  # Binding the LAN and tailnet addresses needs them to exist, and blocky can
  # start before dhcpcd has a lease or tailscale is up. Allowing non-local
  # binds removes that race instead of making blocky wait for either.
  boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;

  networking.firewall.interfaces = {
    enp4s0 = {
      allowedUDPPorts = [ 53 ];
      allowedTCPPorts = [ 53 ];
    };
    tailscale0 = {
      allowedUDPPorts = [ 53 ];
      allowedTCPPorts = [ 53 ];
    };
  };
}
