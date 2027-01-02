{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  grafanaDir = config.services.grafana.dataDir;
  tailnet = import ../common/tailnet.nix;

  # What magpie's nightly backup stops on purpose (../magpie/backup-paused.nix),
  # as Alertmanager regexes: the only alerts BackupWindow below may hold back.
  # `[.]`, not `\.`: Alertmanager's matcher parser rejects unknown escapes.
  backupPaused = import ../magpie/backup-paused.nix;
  backupPausedRegex =
    field:
    lib.concatMapStringsSep "|" (lib.replaceStrings [ "." ] [ "[.]" ]) (
      lib.concatMap (p: p.${field} or [ ]) backupPaused
    );
  # Longest run in the 60 days before this went in: 114 min; usual: 15 min.
  backupWindowMax = "2h";

  # Black-box probes: everything else here is measured from inside the
  # hosts, so nothing noticed a vhost answering 502, Authelia breaking, or
  # Stalwart's own certificate (it runs its ACME outside security.acme)
  # running out. blackbox_exporter asks over the network instead.
  #
  # Every nginx vhost on both servers, over the tailnet: drake doesn't take
  # MagicDNS, so each vhost gets its own module that connects to the host's
  # tailnet name with that vhost as Host and SNI. Redirects aren't followed
  # (they point at names drake can't resolve) and count as up: a gated vhost
  # answers 302 to Authelia, so for those the probe covers nginx, the
  # certificate and Authelia, not the app behind them. The apex returns 444
  # on purpose and isn't a ".agrshv.dev" name, so it's left out.
  probeVhosts =
    host: nixos:
    map
      (vhost: {
        name = vhost;
        inherit host;
        module = "vhost_${vhost}";
        target = "https://${host}.${tailnet.baseDomain}/";
      })
      (lib.filter (lib.hasSuffix ".agrshv.dev") (lib.attrNames nixos.config.services.nginx.virtualHosts));
  probes =
    probeVhosts "magpie" inputs.self.nixosConfigurations.magpie
    ++ probeVhosts "drake" { inherit config; }
    # drake's public endpoints by their public names (drake reaches its own
    # public address).
    ++ map (p: p // { host = "drake"; }) [
      {
        name = "ntfy.agrshv.dev:2443"; # until #28 drops the port
        module = "https";
        target = "https://ntfy.agrshv.dev:2443/v1/health";
      }
      {
        name = "mail.agrshv.dev:443";
        module = "https";
        target = "https://mail.agrshv.dev/";
      }
      {
        name = "mail.agrshv.dev:25";
        module = "smtp_starttls";
        target = "mail.agrshv.dev:25";
      }
      {
        name = "mail.agrshv.dev:465";
        module = "tls";
        target = "mail.agrshv.dev:465";
      }
      {
        name = "mail.agrshv.dev:993";
        module = "tls";
        target = "mail.agrshv.dev:993";
      }
    ];

  httpProbe = extra: {
    prober = "http";
    timeout = "10s";
    http = {
      preferred_ip_protocol = "ip4";
      fail_if_not_ssl = true;
      follow_redirects = false;
      valid_status_codes = [
        200
        301
        302
        303
        307
        308
      ];
    }
    // extra;
  };
  blackboxConfig = {
    modules = {
      https = httpProbe { };
      tls = {
        prober = "tcp";
        timeout = "10s";
        tcp = {
          preferred_ip_protocol = "ip4";
          tls = true;
        };
      };
      smtp_starttls = {
        prober = "tcp";
        timeout = "10s";
        tcp = {
          preferred_ip_protocol = "ip4";
          query_response = [
            { expect = "^220 "; }
            { send = "EHLO drake.agrshv.dev\r"; }
            { expect = "^250[ -]STARTTLS"; }
            { send = "STARTTLS\r"; }
            { expect = "^220"; }
            { starttls = true; }
            { send = "QUIT\r"; }
          ];
        };
      };
    }
    // lib.listToAttrs (
      map (
        p:
        lib.nameValuePair p.module (httpProbe {
          headers.Host = p.name;
          tls_config.server_name = p.name;
        })
      ) (lib.filter (p: lib.hasPrefix "vhost_" p.module) probes)
    );
  };

  magpieJobs = [
    {
      name = "smartctl";
      port = 9633;
    }
    {
      name = "postgres";
      port = 9187;
    }
    {
      name = "blocky";
      port = 9110;
    }
    {
      name = "hass"; # Home Assistant (../magpie/home-assistant.nix)
      port = 9123;
    }
  ];
  drakeJobs = [
    {
      name = "vmalert";
      port = 8880;
    }
    {
      name = "alertmanager";
      port = 9093;
    }
    {
      name = "grafana";
      port = 3000;
    }
    # Not the alerting path, but drake-local all the same (./headscale.nix).
    {
      name = "headscale";
      port = 9095;
    }
    # The exporter's own metrics; the probes are the `probe` job below.
    {
      name = "blackbox";
      port = 9115;
    }
  ];

  # Node Exporter Full (grafana.com/grafana/dashboards/1860). Its datasource is
  # a template variable, so it picks up the provisioned VictoriaMetrics one.
  dashboards = pkgs.linkFarm "grafana-dashboards" [
    {
      name = "node-exporter-full.json";
      path = pkgs.fetchurl {
        url = "https://grafana.com/api/dashboards/1860/revisions/46/download";
        hash = "sha256-5Y3cXcU11MkB+U2pZIvD49Wue2946Y4YW86LKJlhzqM=";
      };
    }
  ];
in
{
  # Monitoring for both hosts, kept off magpie so it still reports when
  # magpie is the thing that's down.
  #
  #   node_exporter (both hosts) ──scrape──> VictoriaMetrics ──> vmalert ──> Alertmanager ──> ntfy
  #   laptop, infra CI ─────────────────push (/api/v2/alerts)──────────────────┘
  #   journald      (both hosts) ──upload──> VictoriaLogs
  #   Grafana reads both.
  #
  # Grafana: https://grafana.agrshv.dev, through nginx (./nginx.nix) and
  # Authelia on magpie, tailnet peers only. The name exists only as a
  # MagicDNS record (../drake/headscale.nix), not in public DNS.
  # Break-glass when magpie (and so Authelia) is down:
  #   ssh -L 3000:127.0.0.1:3000 drake  → http://localhost:3000, user admin,
  #   password from `ssh drake sudo cat /var/lib/grafana/admin-password`.
  # Every alert goes through Alertmanager (grouping, silences, resolved
  # messages): unit failures on both hosts as a vmalert rule on node_exporter's
  # systemd collector, the laptop's and infra CI's as pushed events. The one
  # exception is alert-path-check below, which reports a broken alert path
  # around it.

  monitoring.victoriaLogsUrl = "http://127.0.0.1:9428";

  services.victoriametrics = {
    enable = true;
    listenAddress = "127.0.0.1:8428";
    retentionPeriod = "180d";
    prometheusConfig = {
      global.scrape_interval = "30s";
      scrape_configs = [
        {
          job_name = "node";
          static_configs = [
            {
              targets = [ "127.0.0.1:9100" ];
              labels.host = "drake";
            }
            {
              targets = [ "magpie.ts.agrshv.dev:9100" ];
              labels.host = "magpie";
            }
          ];
        }
        {
          job_name = "victoria";
          static_configs = [
            {
              targets = [
                "127.0.0.1:8428"
                "127.0.0.1:9428"
              ];
            }
          ];
        }
      ]
      # Service exporters on magpie (../magpie/metrics.nix).
      ++ map (job: {
        job_name = job.name;
        static_configs = [
          {
            targets = [ "magpie.ts.agrshv.dev:${toString job.port}" ];
            labels.host = "magpie";
          }
        ];
      }) magpieJobs
      # The alerting path itself, so a broken link shows up as up == 0.
      ++ map (job: {
        job_name = job.name;
        static_configs = [
          {
            targets = [ "127.0.0.1:${toString job.port}" ];
            labels.host = "drake";
          }
        ];
      }) drakeJobs
      # Black-box probes (top of this file), every 2 minutes: often enough,
      # and Stalwart doesn't see an SMTP session every 30 seconds.
      ++ [
        {
          job_name = "probe";
          scrape_interval = "2m";
          metrics_path = "/probe";
          static_configs = map (p: {
            targets = [ p.target ];
            labels = {
              inherit (p) host module;
              probe = p.name;
            };
          }) probes;
          relabel_configs = [
            {
              source_labels = [ "__address__" ];
              target_label = "__param_target";
            }
            {
              source_labels = [ "module" ];
              target_label = "__param_module";
            }
            {
              source_labels = [ "probe" ];
              target_label = "instance";
            }
            {
              target_label = "__address__";
              replacement = "127.0.0.1:9115";
            }
          ];
        }
      ];
    };
  };

  services.prometheus.exporters.blackbox = {
    enable = true;
    listenAddress = "127.0.0.1";
    port = 9115;
    configFile = (pkgs.formats.yaml { }).generate "blackbox.yml" blackboxConfig;
  };

  services.victorialogs = {
    enable = true;
    # magpie uploads its journal over the tailnet; the firewall below keeps
    # this off the public interface.
    listenAddress = ":9428";
    extraOptions = [ "-retentionPeriod=30d" ];
  };

  services.vmalert.instances.default = {
    enable = true;
    settings = {
      "datasource.url" = "http://127.0.0.1:8428";
      "notifier.url" = [ "http://127.0.0.1:9093" ];
      "httpListenAddr" = "127.0.0.1:8880";
    };
    rules.groups = [
      {
        name = "hosts";
        rules = [
          {
            alert = "HostDown";
            expr = ''up{job="node"} == 0'';
            for = "5m";
            annotations.summary = "{{ $labels.host }} has not answered a scrape for 5 minutes";
          }
          {
            alert = "DiskAlmostFull";
            expr = ''
              1 - node_filesystem_avail_bytes{fstype!~"tmpfs|ramfs|overlay|squashfs|vfat"}
                / node_filesystem_size_bytes{fstype!~"tmpfs|ramfs|overlay|squashfs|vfat"} > 0.85
            '';
            for = "30m";
            annotations.summary = "{{ $labels.host }}: {{ $labels.mountpoint }} is {{ $value | humanizePercentage }} full";
          }
          {
            alert = "CertExpiringSoon";
            expr = "acme_cert_not_after_seconds - time() < 14 * 86400";
            annotations.summary = "{{ $labels.domain }} on {{ $labels.host }} expires in {{ $value | humanizeDuration }}; check acme-order-renew-{{ $labels.domain }}";
          }
          {
            # Backups run nightly at 03:00 (+15 min jitter); allow a missed night's slack.
            alert = "BackupStale";
            expr = "time() - restic_last_success_timestamp_seconds > 30 * 3600";
            annotations.summary = "Last successful restic backup {{ $labels.backup }} was {{ $value | humanizeDuration }} ago";
          }
          {
            # BackupStale needs the metric to exist: a host whose backup has
            # never succeeded (a reinstall, a broken first run) has none.
            # absent_over_time keeps vmalert restarts and short scrape gaps
            # from tripping it.
            alert = "BackupNeverSucceeded";
            expr =
              lib.concatMapStringsSep " or "
                (b: ''absent_over_time(restic_last_success_timestamp_seconds{backup="${b}"}[30h])'')
                [
                  "magpie"
                  "drake"
                ];
            annotations.summary = "No successful restic backup {{ $labels.backup }} recorded for 30 hours";
          }
          {
            # Two failed scrapes in a row (2-minute interval).
            alert = "ProbeFailed";
            expr = "probe_success == 0";
            for = "5m";
            annotations.summary = "{{ $labels.probe }} on {{ $labels.host }} fails its {{ $labels.module }} probe from drake";
          }
          {
            # The certificate actually served, so it also covers Stalwart's,
            # which CertExpiringSoon (security.acme only) can't see.
            alert = "ProbeCertExpiringSoon";
            expr = "probe_ssl_earliest_cert_expiry - time() < 14 * 86400";
            annotations.summary = "{{ $labels.probe }} on {{ $labels.host }} serves a certificate that expires in {{ $value | humanizeDuration }}";
          }
          {
            # The monthly btrfs scrub (../common/nixos.nix) only logs what it
            # finds; so does the kernel on a read that fails its checksum.
            alert = "BtrfsDeviceErrors";
            expr = "increase(node_btrfs_device_errors_total[1d]) > 0";
            annotations.summary = "{{ $labels.device }} on {{ $labels.host }} logged {{ $value }} new btrfs {{ $labels.type }} errors: check the scrub log and SMART";
          }
          {
            # Hosts have HostDown; this covers the service exporters.
            alert = "TargetDown";
            expr = ''up{job!="node"} == 0'';
            for = "10m";
            annotations.summary = "{{ $labels.job }} on {{ $labels.host }} has not answered a scrape for 10 minutes";
          }
        ];
      }
      {
        name = "units";
        rules = [
          {
            # Any failed systemd unit on magpie or drake. A oneshot stays
            # failed until its next successful run, a crash-looping service
            # until its start limit lets go: both resolve by themselves.
            alert = "UnitFailed";
            expr = ''node_systemd_unit_state{state="failed"} == 1'';
            for = "2m";
            annotations.summary = "{{ $labels.name }} failed on {{ $labels.host }}";
          }
        ];
      }
      {
        name = "backup";
        rules = [
          {
            # Not a problem by itself: magpie's restic run stops the services
            # in ../magpie/backup-paused.nix, and this holds back the probe and
            # scrape alerts that raises (inhibit_rules below; its own route
            # goes nowhere). Only for the first backupWindowMax of a run, so a
            # backup that hangs with those services stopped still alerts.
            # keep_firing_for covers the services starting up again after
            # restic's cleanup hook.
            alert = "BackupWindow";
            expr =
              let
                running = ''node_systemd_unit_state{host="magpie",name="restic-backups-magpie.service",state="activating"}'';
              in
              "${running} == 1 unless on(host) min_over_time(${running}[${backupWindowMax}]) == 1";
            keep_firing_for = "10m";
            annotations.summary = "Nightly backup on {{ $labels.host }}: its paused services' alerts are held back";
          }
        ];
      }
      {
        name = "services";
        rules = [
          {
            alert = "PostgresDown";
            expr = "pg_up == 0";
            for = "5m";
            annotations.summary = "Postgres on {{ $labels.host }} is down: Immich, Paperless, Authelia, Forgejo and the *arr apps depend on it";
          }
          {
            alert = "DiskSmartFailing";
            expr = "smartctl_device_smart_status != 1";
            annotations.summary = "{{ $labels.device }} on {{ $labels.host }} reports SMART failure: replace it, check the last backup";
          }
          {
            alert = "DiskWearHigh";
            expr = "smartctl_device_percentage_used > 80";
            annotations.summary = "{{ $labels.device }} on {{ $labels.host }} has used {{ $value }}% of its rated endurance";
          }
          {
            alert = "DiskReallocatedSectors";
            expr = ''smartctl_device_attribute{attribute_name="Reallocated_Sector_Ct",attribute_value_type="raw"} > 0'';
            annotations.summary = "{{ $labels.device }} on {{ $labels.host }} has {{ $value }} reallocated sectors";
          }
        ];
      }
    ];
  };

  # vmalert only speaks the Alertmanager API; Alertmanager hands alerts to ntfy,
  # whose built-in "alertmanager" template turns the webhook JSON into a
  # readable message. Same topic and token as the unit-failure alerts.
  services.prometheus.alertmanager = {
    enable = true;
    # Loopback for vmalert, plus the tailnet for pushed alerts (the laptop,
    # infra CI on magpie's runner); the firewall below opens it on tailscale0
    # only. No auth of its own: the Headscale policy (./headscale.nix) lets
    # only swift and the servers reach drake on ports other than 443/2443.
    listenAddress = "0.0.0.0";
    port = 9093;
    # Provides NTFY_TOKEN (the `drake` publisher, ./ntfy.nix), substituted
    # into the config below with envsubst.
    environmentFile = config.sops.secrets."ntfy/publish-env".path;
    # Single instance: no HA gossip listener on *:9094.
    extraFlags = [ "--cluster.listen-address=" ];
    configuration = {
      route = {
        receiver = "ntfy";
        group_by = [
          "alertname"
          "host"
        ];
        group_wait = "30s";
        group_interval = "5m";
        repeat_interval = "12h";
        routes = [
          {
            # Only an inhibit source (see inhibit_rules): nothing to send.
            matchers = [ ''alertname="BackupWindow"'' ];
            receiver = "null";
          }
          {
            # Pushed events (laptop unit failures, infra CI drift) carry a
            # fixed endsAt: their "resolved" would only mean the time ran out.
            matchers = [ ''source="push"'' ];
            receiver = "ntfy-events";
          }
        ];
      };
      # A host that's down fails every probe against it: say so once.
      inhibit_rules = [
        {
          source_matchers = [ ''alertname="HostDown"'' ];
          target_matchers = [ ''alertname="ProbeFailed"'' ];
          equal = [ "host" ];
        }
        # magpie's nightly backup stops a fixed set of services (BackupWindow
        # above): hold back their probes and scrapes, nothing else.
        {
          source_matchers = [ ''alertname="BackupWindow"'' ];
          target_matchers = [
            ''alertname="ProbeFailed"''
            ''probe=~"${backupPausedRegex "vhosts"}"''
          ];
          equal = [ "host" ];
        }
        {
          source_matchers = [ ''alertname="BackupWindow"'' ];
          target_matchers = [
            ''alertname="TargetDown"''
            ''job=~"${backupPausedRegex "jobs"}"''
          ];
          equal = [ "host" ];
        }
      ];
      receivers =
        let
          ntfy = sendResolved: {
            url = "http://127.0.0.1:2586/alerts?template=alertmanager&priority=high&tags=chart_with_upwards_trend";
            send_resolved = sendResolved;
            http_config.authorization.credentials = "$NTFY_TOKEN";
          };
        in
        [
          { name = "null"; }
          {
            name = "ntfy";
            webhook_configs = [ (ntfy true) ];
          }
          {
            name = "ntfy-events";
            webhook_configs = [ (ntfy false) ];
          }
        ];
    };
  };

  # Alerts travel vmalert -> Alertmanager -> ntfy, so a break there would be
  # silent. Check it from outside that path: a failing check fails this unit,
  # and this unit (the only one; see ./ntfy.nix) posts its failure to ntfy
  # directly through ../common/ntfy-alerts.nix.
  #
  # That still leaves drake itself: if it dies, the whole alerting stack and
  # ntfy die with it and nothing says so. So the check also reports to
  # healthchecks.io, outside both hosts: a success ping every 15 minutes, /fail
  # when the check fails. Silence (drake down) or /fail makes healthchecks.io
  # alert on its own. Check settings there: period 15 min, grace 30 min (a
  # deploy restarts the timer). Its notifications must not go to an
  # @agrshv.dev address or this ntfy: both live on drake.
  #
  # `healthchecks/ping-url` in secrets/drake.yaml: the check's full ping URL,
  # e.g. https://hc-ping.com/<uuid>.
  sops.secrets."healthchecks/ping-url" = { };

  systemd.services.alert-path-check = {
    description = "Check that vmalert and Alertmanager can deliver alerts";
    after = [ "victoriametrics.service" ];
    onFailure = [ "ntfy-alert@%N.service" ];
    path = [
      pkgs.curl
      pkgs.jq
    ];
    serviceConfig.Type = "oneshot";
    script = ''
      q() {
        curl -fsS -m 10 http://127.0.0.1:8428/api/v1/query --data-urlencode "query=$1" \
          | jq -r '.data.result[0].value[1] // "missing"'
      }
      # A failed ping is logged, not fatal: healthchecks.io notices the
      # missing ping by itself.
      hc() {
        curl -fsS -m 10 --retry 3 -o /dev/null \
          "$(cat ${config.sops.secrets."healthchecks/ping-url".path})$1" \
          || echo "healthchecks.io ping failed"
      }
      fail() {
        echo "$1"
        hc /fail
        exit 1
      }
      up=$(q 'min(up{job=~"vmalert|alertmanager"})')
      failed=$(q 'sum(increase(alertmanager_notifications_failed_total[30m]))')
      echo "vmalert/alertmanager up: $up, failed notifications (30m): $failed"
      [ "$up" = 1 ] || fail "vmalert or Alertmanager is not being scraped as up"
      [ "$failed" = missing ] || [ "''${failed%%.*}" = 0 ] || fail "Alertmanager failed to deliver $failed notifications"
      hc ""
    '';
  };
  systemd.timers.alert-path-check = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      # Relative to the timer starting, not boot: on a deploy OnBootSec has
      # long passed and would fire inside the switch, before the new scrape
      # targets exist, failing the switch (and deploy-rs rolls back).
      OnActiveSec = "15min";
      OnUnitActiveSec = "15min";
    };
  };

  services.grafana = {
    enable = true;
    declarativePlugins = [ pkgs.grafanaPlugins.victoriametrics-logs-datasource ];
    settings = {
      server = {
        http_addr = "127.0.0.1";
        http_port = 3000;
        domain = "grafana.agrshv.dev";
        root_url = "https://grafana.agrshv.dev/";
      };
      security = {
        admin_user = "admin";
        admin_password = "$__file{${grafanaDir}/admin-password}";
        secret_key = "$__file{${grafanaDir}/secret-key}";
      };
      # Authelia identifies the user; nginx passes it as Remote-User. Only
      # nginx on loopback may set it (Grafana listens on loopback only). A
      # request without the header (the break-glass tunnel) gets the normal
      # login form.
      "auth.proxy" = {
        enabled = true;
        header_name = "Remote-User";
        header_property = "username";
        auto_sign_up = true;
        whitelist = "127.0.0.1";
        headers = "Groups:Remote-Groups";
      };
      # Authelia only lets group admins through (see its access_control on
      # magpie), so everyone signed up this way is an admin.
      users.auto_assign_org_role = "Admin";
      analytics = {
        reporting_enabled = false;
        check_for_updates = false;
      };
    };
    provision = {
      enable = true;
      datasources.settings.datasources = [
        {
          name = "VictoriaMetrics";
          uid = "victoriametrics";
          type = "prometheus";
          url = "http://127.0.0.1:8428";
          isDefault = true;
        }
        {
          name = "VictoriaLogs";
          uid = "victorialogs";
          type = "victoriametrics-logs-datasource";
          url = "http://127.0.0.1:9428";
        }
      ];
      dashboards.settings.providers = [
        {
          name = "default";
          options.path = dashboards;
        }
      ];
    };
  };

  # Generated once and kept in Grafana's state dir instead of sops: nothing
  # outside Grafana needs them, and losing them only means a new password.
  systemd.services.grafana.preStart = lib.mkBefore ''
    umask 077
    for f in admin-password secret-key; do
      if [ ! -s ${grafanaDir}/$f ]; then
        ${pkgs.openssl}/bin/openssl rand -base64 33 | tr -d '\n/+=' > ${grafanaDir}/$f
      fi
    done
  '';

  # VictoriaLogs ingest from magpie; Alertmanager for pushed alerts.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
    9428
    9093
  ];

  security.acme.certs."grafana.agrshv.dev".reloadServices = [ "nginx.service" ];
  sops.secrets."acme/env".restartUnits = [ "acme-grafana.agrshv.dev.service" ];

  services.nginx.virtualHosts."grafana.agrshv.dev" = {
    forceSSL = true;
    useACMEHost = "grafana.agrshv.dev";
    extraConfig = ''
      # Tailnet peers only (the address comes from the SNI router's PROXY header).
      allow ${tailnet.prefix};
      deny all;
    '';
    # Forward-auth against Authelia on magpie, over the tailnet. By address,
    # not name: nginx resolves proxy_pass hosts once at startup, and a name
    # would pin whatever it resolved to then. magpie's nginx admits the
    # tailnet through its country gate.
    locations."/internal/authelia/authz" = {
      proxyPass = "https://${tailnet.hosts.magpie}/api/authz/auth-request";
      recommendedProxySettings = false;
      extraConfig = ''
        internal;
        proxy_ssl_server_name on;
        proxy_ssl_verify on;
        # The default depth of 1 rejects Let's Encrypt's leaf -> intermediate -> root.
        proxy_ssl_verify_depth 2;
        proxy_ssl_trusted_certificate /etc/ssl/certs/ca-certificates.crt;
        proxy_ssl_name auth.agrshv.dev;
        proxy_set_header Host auth.agrshv.dev;
        proxy_set_header Cookie $http_cookie;
        proxy_set_header X-Original-Method $request_method;
        proxy_set_header X-Original-URL $scheme://$http_host$request_uri;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header Content-Length "";
        proxy_pass_request_body off;
      '';
    };
    locations."/" = {
      proxyPass = "http://127.0.0.1:3000";
      proxyWebsockets = true; # Grafana Live
      extraConfig = ''
        auth_request /internal/authelia/authz;
        auth_request_set $user   $upstream_http_remote_user;
        auth_request_set $groups $upstream_http_remote_groups;
        proxy_set_header Remote-User   $user;
        proxy_set_header Remote-Groups $groups;
        error_page 401 =302 https://auth.agrshv.dev/?rd=$scheme://$http_host$request_uri;
      '';
    };
  };
}
