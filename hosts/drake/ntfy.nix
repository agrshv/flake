{ config, pkgs, ... }:
{
  sops.secrets = {
    "acme/env".restartUnits = [ "acme-ntfy.agrshv.dev.service" ];
    # The server's own: NTFY_AUTH_USERS / NTFY_AUTH_TOKENS (declarative auth
    # db entries). Users: `agrshv` (admin, the phone; password in Bitwarden,
    # "drake ntfy") and one write-only publisher per host, `drake` and
    # `home-server` for magpie (its name before the rename; renaming the user
    # means a new token in both hosts' secrets). Random passwords nobody
    # keeps; they publish with their token. Read only by ntfy itself, never by
    # a publisher.
    "ntfy/env".restartUnits = [ "ntfy-sh.service" ];
    # NTFY_TOKEN=<the `drake` user's token>, for everything on this host that
    # publishes: Alertmanager (./monitoring.nix), ntfy-alert@ / ntfy-ok@
    # below, jobscout (./jobscout.nix). Only Alertmanager runs long enough to
    # need a restart; the others are oneshots that read it on every run.
    "ntfy/publish-env".restartUnits = [ "alertmanager.service" ];
  };

  # DNS-01 via the drake-wide ACME defaults in ./nginx.nix. ntfy keeps its own
  # :2443 listener and cert (clients have the port in their URLs) rather than
  # going through nginx.
  security.acme.certs."ntfy.agrshv.dev".reloadServices = [ "ntfy-sh.service" ];

  services.ntfy-sh = {
    enable = true;
    environmentFile = config.sops.secrets."ntfy/env".path;
    settings = {
      # 2443 because stalwart owned 443 when this was set up. A plain-HTTP
      # listener on loopback stays too — the alert units, Alertmanager and the
      # vmalert healthcheck publish there, so local notifications never depend
      # on the certificate or the firewall. Pinned: 26.11 moved the module's
      # default to [::1]:2586, which every one of those 127.0.0.1 URLs misses.
      listen-http = "127.0.0.1:2586";
      base-url = "https://ntfy.agrshv.dev:2443";
      listen-https = ":2443";
      key-file = "/run/credentials/ntfy-sh.service/key.pem";
      cert-file = "/run/credentials/ntfy-sh.service/cert.pem";
      # Not an open relay: only the declarative users above may read or write.
      auth-default-access = "deny-all";
      # Except UnifiedPush: app servers
      # publish to the phone's random up<id> topics without credentials. They
      # may only write; reading still takes the admin user.
      # The publishers (see ntfy/env above) may only write, and only to their
      # own topics, so a leaked token can't read anything or spam elsewhere.
      auth-access = [
        "*:up*:write-only"
        "drake:alerts:write-only"
        "drake:jobs:write-only"
        "home-server:documents:write-only"
        "home-server:albums:write-only"
        "home-server:home:write-only" # Home Assistant (../magpie/home-assistant.nix)
        "home-server:changes:write-only" # changedetection.io (../magpie/changedetection.nix)
      ];
      # Lets the iOS app get instant delivery from a self-hosted server.
      upstream-base-url = "https://ntfy.sh";
    };
  };

  systemd.services.ntfy-sh = {
    # The cert is acme-owned under /var/lib/acme; LoadCredential (set up by
    # PID 1) hands it to the DynamicUser sandbox without loosening ownership.
    # Order after the issuing unit itself: this nixpkgs has no
    # acme-finished-<domain>.target, and naming a unit that doesn't exist
    # silently drops the ordering — which is how the first deploy raced ACME
    # and died at step CREDENTIALS.
    after = [ "acme-ntfy.agrshv.dev.service" ];
    wants = [ "acme-ntfy.agrshv.dev.service" ];
    serviceConfig.LoadCredential = [
      "cert.pem:/var/lib/acme/ntfy.agrshv.dev/fullchain.pem"
      "key.pem:/var/lib/acme/ntfy.agrshv.dev/key.pem"
    ];
  };

  # Unit failures go through Alertmanager like every alert (the UnitFailed
  # rule in ./monitoring.nix). The direct handler is kept only for units that
  # opt in — alert-path-check, which reports a broken Alertmanager path and
  # so can't rely on it. It publishes over loopback, so it never depends on
  # the certificate or the firewall.
  ntfyAlerts = {
    allServices = false;
    url = "http://127.0.0.1:2586/alerts";
    environmentFile = config.sops.secrets."ntfy/publish-env".path;
  };

  # Success pings stay opt-in per unit, e.g.
  #   onSuccess = [ "ntfy-ok@restic-backups-drake.service" ];
  systemd.services."ntfy-ok@" = {
    description = "ntfy success ping: %i";
    serviceConfig = {
      Type = "oneshot";
      EnvironmentFile = config.sops.secrets."ntfy/publish-env".path;
    };
    scriptArgs = "%i";
    script = ''
      ${pkgs.curl}/bin/curl -fsS -m 15 \
        -H "Authorization: Bearer $NTFY_TOKEN" \
        -H "Title: $1 completed on drake" \
        -H "Priority: low" \
        -H "Tags: white_check_mark" \
        -d "ok" \
        http://127.0.0.1:2586/alerts
    '';
  };

  networking.firewall.allowedTCPPorts = [ 2443 ];
}
