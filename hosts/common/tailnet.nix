# Plain attribute set (not a module), imported where needed: the tailnet that
# Headscale on drake coordinates (../drake/headscale.nix).
{
  # The control server, behind drake's nginx.
  serverUrl = "https://hs.agrshv.dev";

  # MagicDNS names are <node>.ts.agrshv.dev; it must not contain the server's
  # own name.
  baseDomain = "ts.agrshv.dev";

  # Tailscale clients expect addresses inside 100.64.0.0/10. Allowlists that
  # trust the tailnet (nginx gates, tinyproxy) use this.
  prefix = "100.64.0.0/24";

  # Headscale hands addresses out sequentially from the prefix and can't pin
  # them, so registration order decides: register the nodes in this order,
  # then compare with `headscale nodes list` on drake. A node registered again
  # from scratch gets the next free address: update it here and redeploy.
  # Everything that needs a peer's address (DNS records, the access policy,
  # /etc/hosts on the servers, blocky's listener) reads it from here.
  hosts = {
    drake = "100.64.0.1"; # tag:server, tag:exit
    magpie = "100.64.0.2"; # tag:server
    swift = "100.64.0.3"; # user agrshv
    starling = "100.64.0.4"; # user agrshv, Android phone
    starling-private = "100.64.0.5"; # user agrshv, the phone's Private Space
  };

  # Destinations the home ISP interferes with, routed out through drake (a
  # subnet route there): wrtag's MusicBrainz lookups and the Internet
  # Archive, where the Cover Art Archive's images live. The Archive's US
  # block is blocked outright, the Canadian data nodes throttled to ~30 KB/s,
  # which blows wrtag's hardcoded 30s cover-download timeout.
  routes = {
    musicbrainz = "142.132.241.153/32";
    internet-archive-us = "207.241.224.0/20";
    internet-archive-ca-246 = "204.62.246.0/23";
    internet-archive-ca-248 = "204.62.248.0/23";
  };
}
