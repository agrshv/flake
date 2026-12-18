{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ntfyAlerts;

  # A top-level `service.d/` drop-in applies to every system service, so any
  # unit that ends up failed triggers ntfy-alert@<its name> without having to
  # list it. systemd fires OnFailure= on every failure, even one a Restart=
  # policy will retry, so the handler checks the unit is still failed before
  # alerting (see the script): flapping is one alert at the start limit, not
  # one per attempt.
  #
  # The second drop-in keeps the handler from alerting about itself. systemd
  # reads all drop-ins in file-name order regardless of directory, so the
  # empty `OnFailure=` in 20-* resets the list that 10-* just added.
  dropins = pkgs.runCommand "ntfy-alert-dropins" { } ''
    mkdir -p $out/lib/systemd/system/service.d $out/lib/systemd/system/ntfy-alert@.service.d
    cat > $out/lib/systemd/system/service.d/10-ntfy-alert.conf <<'EOF'
    [Unit]
    OnFailure=ntfy-alert@%N.service
    EOF
    cat > $out/lib/systemd/system/ntfy-alert@.service.d/20-no-recursion.conf <<'EOF'
    [Unit]
    OnFailure=
    EOF
  '';
in
{
  options.ntfyAlerts = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether to install the ntfy-alert@ handler at all.";
    };
    url = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "https://ntfy.agrshv.dev:2443/alerts";
      description = "ntfy publish URL, topic included. Set this or alertmanagerUrl.";
    };
    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "File providing NTFY_TOKEN=<access token>; needed with url only.";
    };
    alertmanagerUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "http://drake.ts.agrshv.dev:9093";
      description = ''
        Alertmanager to push failures to instead of ntfy (drake's, over
        the tailnet: ../drake/monitoring.nix). They arrive as events
        (source="push"): grouped and silenceable like every other alert, but
        without a "resolved" message. No token: Alertmanager listens on the
        tailnet interface only, and the Headscale policy decides who reaches it.
      '';
    };
    allServices = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Alert on a failure of any system service. When false, only units
        that list `ntfy-alert@%N.service` in their own OnFailure= alert.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = (cfg.url == null) != (cfg.alertmanagerUrl == null);
        message = "ntfyAlerts: set exactly one of url and alertmanagerUrl.";
      }
      {
        assertion = cfg.url == null || cfg.environmentFile != null;
        message = "ntfyAlerts: url needs an environmentFile with NTFY_TOKEN.";
      }
    ];

    systemd.packages = lib.optional cfg.allServices dropins;

    # The instance (%i) is the failed unit's name without the .service suffix.
    systemd.services."ntfy-alert@" = {
      description = "ntfy failure alert: %i";
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
      }
      // lib.optionalAttrs (cfg.environmentFile != null) {
        EnvironmentFile = cfg.environmentFile;
      };
      scriptArgs = "%i";
      script = ''
        # OnFailure= fires on every failure, including ones a Restart= policy
        # is about to retry. Alert only if the unit is still failed: a unit
        # that is waiting to restart or already back up recovered by itself,
        # and a real crash loop ends in "failed" once it hits its start limit.
        state=$(${pkgs.systemd}/bin/systemctl show -P ActiveState "$1.service" || true)
        if [ "$state" != failed ]; then
          echo "$1 is $state, not failed; not alerting"
          exit 0
        fi

        status=$(${pkgs.systemd}/bin/systemctl status --no-pager -n 12 "$1" 2>&1 | tail -12 || true)
        # A failure at boot can come before the network is fully usable, and
        # one lost alert is the failure mode this exists to prevent: retry.
      ''
      + (
        if cfg.alertmanagerUrl != null then
          ''
            # An event, not a state: it ends by itself after 12 h, and the
            # source="push" route doesn't send "resolved" for it.
            ${pkgs.jq}/bin/jq -n \
              --arg unit "$1.service" --arg host ${config.networking.hostName} --arg status "$status" \
              --arg ends "$(${pkgs.coreutils}/bin/date -u -d '+12 hours' +%Y-%m-%dT%H:%M:%SZ)" \
              '[{labels: {alertname: "UnitFailed", host: $host, name: $unit, source: "push"},
                 annotations: {summary: "\($unit) failed on \($host)", description: $status},
                 endsAt: $ends}]' \
            | ${pkgs.curl}/bin/curl -fsS -m 15 --retry 5 --retry-delay 5 --retry-connrefused \
                -H "Content-Type: application/json" --data-binary @- \
                ${cfg.alertmanagerUrl}/api/v2/alerts
          ''
        else
          ''
            ${pkgs.curl}/bin/curl -fsS -m 15 --retry 5 --retry-delay 5 --retry-connrefused \
              -H "Authorization: Bearer $NTFY_TOKEN" \
              -H "Title: $1 failed on ${config.networking.hostName}" \
              -H "Priority: high" \
              -H "Tags: rotating_light" \
              -d "$status" \
              ${cfg.url}
          ''
      );
    };
  };
}
