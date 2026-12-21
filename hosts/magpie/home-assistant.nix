{
  # Home Assistant from nixpkgs (an HA "Core" install: no add-on store, no
  # HACS). Every integration in use must be listed in extraComponents so Nix
  # builds its Python dependencies in; HA can't pip-install them at runtime.
  #
  # Zigbee goes through ZHA, built into HA, with no MQTT broker: the
  # SMLIGHT SLZB-06Mg24U coordinator runs EmberZNet, so in the ZHA setup flow
  # pick radio type "EZSP" and either its serial port (USB into magpie) or
  # `socket://<coordinator-ip>:6638` (over Ethernet/PoE; give it a DHCP
  # reservation). Listing "zha" makes the module grant the serial-device
  # access (dialout, char-ttyUSB/ACM) a USB coordinator needs.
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
      "zha"
    ];
    config = {
      default_config = { };
      http = {
        server_host = [
          "127.0.0.1"
          "::1"
        ];
        # Behind nginx: trust its X-Forwarded-For, or HA bans the proxy
        # itself after a few failed logins.
        use_x_forwarded_for = true;
        trusted_proxies = [
          "127.0.0.1"
          "::1"
        ];
      };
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
