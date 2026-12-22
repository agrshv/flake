{ pkgs, pkgs-unstable, ... }:
{
  # Home Assistant from nixpkgs (an HA "Core" install: no add-on store, no
  # HACS). Every integration in use must be listed in extraComponents so Nix
  # builds its Python dependencies in; HA can't pip-install them at runtime.
  #
  # Zigbee devices come in through Zigbee2MQTT (./zigbee2mqtt.nix), not ZHA.
  # Add the MQTT integration once in the UI: broker 127.0.0.1, port 1883,
  # user `homeassistant`, password from sops (`mqtt/homeassistant`). Devices
  # then appear on their own through Zigbee2MQTT's MQTT discovery.
  #
  # Location, units and time zone are set in the onboarding wizard, not here:
  # the `homeassistant:` block would put the home's coordinates in a public
  # repo, and setting it in YAML locks those fields in the UI.
  services.home-assistant = {
    enable = true;
    # From unstable until nixos-26.11 ships 2026.12.2 or later: earlier
    # versions bundle orjson with critical vulnerabilities (HA's repair
    # alert "orjson.markdown_homeassistant", security advisory of
    # 2026-12-11). Drop this once stable catches up.
    package = pkgs-unstable.home-assistant;
    extraComponents = [
      "default_config" # the usual frontend, history, energy, backup, …
      # What the onboarding wizard sets up; without them it errors out.
      "analytics"
      "google_translate"
      "met"
      "radio_browser"
      "shopping_list"
      "isal" # fast compression for the HTTP server; HA warns without it
      "mqtt" # Zigbee2MQTT's devices
      # Notifications through ntfy on drake, set up in the UI: server
      # https://ntfy.agrshv.dev:2443, the `home-server` publisher's token
      # (NTFY_TOKEN in sops `ntfy/env`), topic `home`, its only HA topic
      # (../drake/ntfy.nix). They arrive even while the phone's Private
      # Space, where the companion app lives, is locked.
      "ntfy"
      "prometheus" # sensor history into VictoriaMetrics on drake, see below
      # A button per PC, added in the UI with the PC's MAC; the PC needs
      # Wake-on-LAN enabled in its firmware and network card.
      "wake_on_lan"
      # Model Context Protocol server at /api/mcp, for AI clients; added in
      # the UI. Without it here, its setup fails on missing aiohttp_sse.
      "mcp_server"
    ];
    config = {
      default_config = { };
      # No `http:` block: since 2026.11 HA keeps those settings in its own
      # storage (Settings → System → Network) and flags YAML as deprecated.
      # The first deploy imported ours into /var/lib/hass/.storage (backed up
      # by restic): listen on 127.0.0.1 and ::1, trust X-Forwarded-For from
      # those two as nginx's proxies. On a fresh /var/lib/hass, HA listens
      # on *:8123 (closed by the firewall) and rejects proxied requests with
      # 400 until those are set again under Network.
      # Keep the UI editors working: what they save lands in these files in
      # /var/lib/hass, next to the Nix-generated configuration.yaml.
      "automation ui" = "!include automations.yaml";
      "scene ui" = "!include scenes.yaml";
      "script ui" = "!include scripts.yaml";

      # /api/prometheus without a token: HA listens on loopback only, and
      # the one way in from outside is the tailnet-only metrics vhost below
      # (home.agrshv.dev refuses the path). Only the domains with readings
      # worth graphing, so the phone's tracker and zones stay out of drake.
      prometheus = {
        requires_auth = false;
        namespace = "hass";
        filter.include_domains = [
          "sensor"
          "binary_sensor"
          "switch"
        ];
      };
    };

    # Dashboard cards in place of HACS. The module loads them as Lovelace
    # resources from YAML (lovelace.resource_mode = "yaml"), so the UI's
    # Resources page is read-only; the dashboards themselves stay in HA's
    # storage and remain editable in the UI.
    customLovelaceModules = with pkgs.home-assistant-custom-lovelace-modules; [
      mushroom # cards and chips
      mini-graph-card # compact history graphs
    ];
  };

  # The !include targets must exist, or HA refuses to load the config.
  systemd.tmpfiles.rules = map (f: "f /var/lib/hass/${f} 0644 hass hass") [
    "automations.yaml"
    "scenes.yaml"
    "scripts.yaml"
  ];

  # LAN and tailnet only (internalHosts in ./nginx.nix): the companion app
  # reaches it away from home over the tailnet.
  services.nginx.virtualHosts."home.agrshv.dev" = {
    forceSSL = true;
    useACMEHost = "agrshv.dev";
    locations."/" = {
      proxyPass = "http://127.0.0.1:8123";
      proxyWebsockets = true; # the frontend runs entirely over a websocket
    };
    # Unauthenticated (see prometheus above): served to drake only.
    locations."/api/prometheus".return = "404";
  };

  # Metrics for VictoriaMetrics on drake (../drake/monitoring.nix), like
  # blocky's in ./metrics.nix: /metrics only, on a port the firewall opens
  # to the tailnet alone.
  services.nginx.virtualHosts."hass-metrics" = {
    listen = [
      {
        addr = "0.0.0.0";
        port = 9123;
      }
    ];
    locations."= /metrics".proxyPass = "http://127.0.0.1:8123/api/prometheus";
    locations."/".return = "404";
  };
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 9123 ];
}
