{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  tailnet = import ../common/tailnet.nix;
  inherit (tailnet) hosts routes;

  serverName = lib.removePrefix "https://" tailnet.serverUrl;
  port = 8095; # 8080 is Stalwart's web admin
  metricsPort = 9095;
  stunPort = 3478;
  # drake's public address: what the embedded DERP region advertises. Same
  # address as mail.agrshv.dev.
  publicIPv4 = "129.151.215.242";

  # --- access policy -------------------------------------------------------
  #
  # Everything is denied unless a grant allows it. Peers are named by their
  # address (../common/tailnet.nix), so a new device gets nothing until it is
  # listed there and here — like NetBird's "All" group before.
  #
  #   swift                     -> servers          all         admin
  #   servers                  <-> servers          all         monitoring, logs, wrtag proxy, forward-auth
  #   clients                   -> magpie           53          blocky
  #   phones                    -> servers          tcp/443     web services
  #                                                 tcp/2443    ntfy (own TLS listener on drake)
  #   phones                    -> swift            udp/1716    KDE Connect: identity packet
  #                                                 tcp/1739-1764  files sent to the phone
  #   swift                     -> phones           tcp/1716-1764  KDE Connect: link, files from the phone
  #   clients, magpie          -> internet         all         drake as exit node (opt-in per device)
  #   clients, magpie           -> routed networks  all         drake's subnet routes (tailnet.nix)
  #
  # The phone is two nodes: Android's Private Space is a separate profile with
  # its own VPN, so its Tailscale registers on its own (Play-dependent apps
  # live there, e.g. Symphonium, which streams from Navidrome).
  phones = [
    "starling"
    "starling-private"
  ];
  clients = [ "swift" ] ++ phones;
  viaDrake = clients ++ [ "magpie" ];

  policy = {
    hosts = lib.mapAttrs (_: ip: "${ip}/32") hosts // routes;

    # Tagged nodes register with a tagged pre-auth key, which only a tag
    # owner can create.
    tagOwners = {
      "tag:server" = [ "agrshv@" ];
      "tag:exit" = [ "agrshv@" ];
    };

    # drake advertises the exit node and the routed networks itself (its
    # tailscale flags); these approve them without a manual
    # `headscale nodes approve-routes`.
    autoApprovers = {
      exitNode = [ "tag:exit" ];
      routes = lib.mapAttrs' (_: cidr: lib.nameValuePair cidr [ "tag:exit" ]) routes;
    };

    grants = [
      {
        src = [ "swift" ];
        dst = [ "tag:server" ];
        ip = [ "*" ];
      }
      {
        src = [ "tag:server" ];
        dst = [ "tag:server" ];
        ip = [ "*" ];
      }
      {
        src = clients;
        dst = [ "magpie" ];
        ip = [
          "udp:53"
          "tcp:53"
        ];
      }
      {
        src = phones;
        dst = [ "tag:server" ];
        ip = [
          "tcp:443"
          "tcp:2443"
        ];
      }
      # KDE Connect away from the home Wi-Fi, matching swift's firewall
      # (../swift/network-privacy.nix). Broadcasts don't cross the tailnet:
      # the phone app has swift added by address (swift.ts.agrshv.dev), sends
      # its identity packet there, and kdeconnectd dials the phone back.
      {
        src = phones;
        dst = [ "swift" ];
        ip = [
          "udp:1716"
          "tcp:1739-1764"
        ];
      }
      {
        src = [ "swift" ];
        dst = phones;
        ip = [ "tcp:1716-1764" ];
      }
      {
        src = viaDrake;
        dst = [ "autogroup:internet" ];
        ip = [ "*" ];
      }
      {
        src = viaDrake;
        dst = lib.attrNames routes;
        ip = [ "*" ];
      }
    ];
  };
  policyFile = pkgs.writeText "headscale-policy.json" (builtins.toJSON policy);

  # --- the agrshv.dev names, on the tailnet ---------------------------------
  #
  # What NetBird's agrshv.dev zone did: every nginx vhost on magpie and drake
  # resolves to that server's tailnet address for peers using MagicDNS.
  # Anything else under agrshv.dev (mail, the apex) isn't listed and goes on
  # to the global resolver and public DNS. The control server's own name stays
  # out: a client must reach it over the internet to bring the tailnet up.
  vhostsOn =
    nixos:
    lib.filter (h: lib.hasSuffix ".agrshv.dev" h && h != serverName) (
      lib.attrNames nixos.config.services.nginx.virtualHosts
    );
  recordsFor =
    host: names:
    map (name: {
      inherit name;
      type = "A";
      value = hosts.${host};
    }) names;
  extraRecords =
    recordsFor "magpie" (
      [
        "magpie.agrshv.dev"
        # Kept from before the rename (#68) until nothing uses it.
        "home-server.agrshv.dev"
      ]
      ++ vhostsOn inputs.self.nixosConfigurations.magpie
    )
    ++ recordsFor "drake" (
      [
        "drake.agrshv.dev"
        # Not an nginx vhost: ntfy terminates TLS itself on 2443 (./ntfy.nix).
        "ntfy.agrshv.dev"
      ]
      ++ vhostsOn { inherit config; }
    );
in
{
  # Coordination server for the tailnet (Tailscale clients on every host and
  # device), replacing NetBird cloud: agrshv/flake#85. It only hands out keys,
  # addresses, policy and DNS; traffic goes peer to peer, or through a DERP
  # relay when no direct path works. Tunnels that are up survive this
  # server being down; only new logins and changes wait for it.
  #
  # Users and keys live in its database, not here:
  #   sudo headscale users create agrshv        # swift, the phone (both profiles)
  #   sudo headscale preauthkeys create --tags tag:server,tag:exit --reusable --expiration 87600h   # drake
  #   sudo headscale preauthkeys create --tags tag:server --reusable --expiration 87600h            # magpie
  #   sudo headscale nodes list                 # addresses: compare with ../common/tailnet.nix
  services.headscale = {
    enable = true;
    address = "127.0.0.1";
    inherit port;
    settings = {
      server_url = tailnet.serverUrl;
      metrics_listen_addr = "127.0.0.1:${toString metricsPort}";
      # nginx in front: its X-Forwarded-For carries the client address.
      trusted_proxies = [ "127.0.0.1/32" ];

      prefixes = {
        v4 = tailnet.prefix;
        allocation = "sequential";
      };

      # Own relay on drake (region 999), with Tailscale's public DERP map
      # kept as a fallback. DERP itself runs over HTTPS on the server URL;
      # STUN, for NAT traversal, is plain UDP and must be open in OCI's
      # security list too (agrshv/infra, oci/network.tf).
      derp.server = {
        enabled = true;
        region_id = 999;
        region_code = "drake";
        region_name = "drake (Stockholm)";
        stun_listen_addr = "0.0.0.0:${toString stunPort}";
        automatically_add_embedded_derp_region = true;
        ipv4 = publicIPv4;
      };

      dns = {
        magic_dns = true;
        base_domain = tailnet.baseDomain;
        override_local_dns = true;
        # blocky on magpie, and nothing else: Tailscale races every global
        # resolver, so a public fallback here would answer half the queries
        # unfiltered. The servers don't take this DNS (--accept-dns=false).
        nameservers.global = [ hosts.magpie ];
        extra_records = extraRecords;
      };

      policy.path = policyFile;

      log.level = "info";
    };
  };

  # The CLI talks to the running server over its unix socket, which is
  # group-readable for `headscale`.
  environment.systemPackages = [ config.services.headscale.package ];

  networking.firewall.allowedUDPPorts = [ stunPort ];

  # drake's own tailscale client logs in here too: over loopback, through the
  # same nginx and certificate, instead of hairpinning out to its public
  # address through OCI's gateway.
  networking.hosts."127.0.0.1" = [ serverName ];

  security.acme.certs.${serverName}.reloadServices = [ "nginx.service" ];

  services.nginx.virtualHosts.${serverName} = {
    forceSSL = true;
    useACMEHost = serverName;
    locations."/" = {
      proxyPass = "http://127.0.0.1:${toString port}";
      # The control protocol and DERP both upgrade the connection (with a POST
      # for the former), then hold it open; the map long-poll can sit idle
      # longer than nginx's 60s default.
      proxyWebsockets = true;
      extraConfig = ''
        proxy_buffering off;
        proxy_read_timeout 1h;
        proxy_send_timeout 1h;
      '';
    };
  };
}
