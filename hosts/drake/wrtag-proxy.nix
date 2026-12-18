{ pkgs, ... }:
let
  port = 8888;
  tailnet = import ../common/tailnet.nix;

  # Matched (as extended regexes) against the host of each request. wrtag on
  # magpie needs MusicBrainz, the Cover Art Archive plus the archive.org
  # hosts it redirects images to, and lrclib for lyrics. Anything else is
  # refused, so this can't be used as a general way out of magpie.
  allowedDomains = pkgs.writeText "tinyproxy-filter" ''
    (^|\.)musicbrainz\.org$
    (^|\.)coverartarchive\.org$
    (^|\.)archive\.org$
    (^|\.)lrclib\.net$
  '';
in
{
  # Outbound HTTPS proxy for wrtag on magpie (see ../magpie/wrtag.nix).
  # A network route through drake wasn't enough: MusicBrainz resets
  # about a third of the TLS handshakes forwarded from magpie (the reset
  # comes from 142.132.241.153 itself, right after the ClientHello), while
  # connections drake opens itself always succeed. With the proxy, drake opens
  # the connections. wrtag sends CONNECT, so TLS stays end to end and tinyproxy
  # never sees the traffic.
  services.tinyproxy = {
    enable = true;
    settings = {
      Port = port;
      # Every address, not the tailnet one: that only exists once tailscale is
      # up, so binding to it would race the boot. The firewall opens the port
      # on tailscale0 only, and Allow limits it to tailnet peers.
      Listen = null;
      Allow = tailnet.prefix;
      ConnectPort = 443;
      Filter = allowedDomains;
      FilterType = "ere";
      FilterDefaultDeny = true;
      Timeout = 600;
      LogLevel = "Notice";
    };
  };

  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ port ];
}
