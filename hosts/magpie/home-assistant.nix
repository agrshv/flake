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
    };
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
  };
}
