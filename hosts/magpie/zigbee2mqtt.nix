{
  config,
  authelia,
  ...
}:
let
  # The SMLIGHT SLZB-06Mg24U (EFR32MG24, EmberZNet firmware) on Ethernet/PoE,
  # in "Zigbee coordinator over LAN" mode. The address is a DHCP reservation
  # on the MikroTik; its serial bridge listens on 6638.
  coordinator = "192.168.88.30";

  frontendPort = 8099;
in
{
  # ── MQTT broker ─────────────────────────────────────────────────────────────
  # Loopback only: Zigbee2MQTT and Home Assistant both run on this box. The
  # module hands the password files to mosquitto as credentials, so the
  # root-owned sops files work as they are.
  sops.secrets = {
    "mqtt/zigbee2mqtt".restartUnits = [
      "mosquitto.service"
      "zigbee2mqtt.service"
    ];
    # Typed into HA's MQTT integration once; HA keeps its own copy.
    "mqtt/homeassistant".restartUnits = [ "mosquitto.service" ];
    # The Zigbee network key, a JSON array of 16 bytes. Anyone holding it
    # can read and inject traffic on the network, so it isn't in Nix.
    # Changing it means re-pairing every device.
    "zigbee2mqtt/network_key".restartUnits = [ "zigbee2mqtt.service" ];
  };

  services.mosquitto = {
    enable = true;
    listeners = [
      {
        address = "127.0.0.1";
        port = 1883;
        users = {
          zigbee2mqtt = {
            passwordFile = config.sops.secrets."mqtt/zigbee2mqtt".path;
            acl = [
              "readwrite zigbee2mqtt/#"
              "readwrite homeassistant/#" # discovery and HA's online status
            ];
          };
          homeassistant = {
            passwordFile = config.sops.secrets."mqtt/homeassistant".path;
            acl = [ "readwrite #" ];
          };
        };
      }
    ];
  };

  # ── Zigbee2MQTT ─────────────────────────────────────────────────────────────
  # The module copies these settings over configuration.yaml on every start,
  # so nothing Zigbee2MQTT writes back there survives a restart. That is why
  # the network parameters are pinned here instead of left on GENERATE: a
  # generated set would be replaced by a fresh one each restart, leaving the
  # paired devices on a network that no longer exists. Device names and
  # options set in the frontend go to devices.yaml and groups.yaml, which
  # the module leaves alone.
  sops.templates."zigbee2mqtt.env" = {
    content = ''
      ZIGBEE2MQTT_CONFIG_MQTT_PASSWORD=${config.sops.placeholder."mqtt/zigbee2mqtt"}
      ZIGBEE2MQTT_CONFIG_ADVANCED_NETWORK_KEY=${config.sops.placeholder."zigbee2mqtt/network_key"}
    '';
    restartUnits = [ "zigbee2mqtt.service" ];
  };

  services.zigbee2mqtt = {
    enable = true;
    settings = {
      version = 5; # the settings schema of Zigbee2MQTT 2.x; skips migrations
      serial = {
        port = "tcp://${coordinator}:6638";
        adapter = "ember";
      };
      mqtt = {
        server = "mqtt://127.0.0.1:1883";
        user = "zigbee2mqtt";
      };
      advanced = {
        # Fixed once the first device is paired: changing any of these
        # means re-pairing everything. Channel 15 sits between Wi-Fi
        # channels 1 and 6; the PAN IDs are random, not the defaults.
        channel = 15;
        pan_id = 42116;
        ext_pan_id = [
          189
          207
          226
          226
          97
          24
          64
          247
        ];
        log_output = [ "console" ]; # to the journal, not files in the data dir
      };
      frontend = {
        enabled = true;
        host = "127.0.0.1";
        port = frontendPort;
        url = "https://zigbee.agrshv.dev";
      };
      # homeassistant.enabled defaults to on with services.home-assistant.
    };
  };

  systemd.services.zigbee2mqtt = {
    after = [ "mosquitto.service" ];
    wants = [ "mosquitto.service" ];
    serviceConfig.EnvironmentFile = config.sops.templates."zigbee2mqtt.env".path;
  };

  # The frontend has no login of its own and can pair, remove and reflash
  # devices: LAN and tailnet only (internalHosts in ./nginx.nix) and behind
  # Authelia two-factor (rule in ./authelia.nix).
  services.nginx.virtualHosts."zigbee.agrshv.dev" = {
    forceSSL = true;
    useACMEHost = "agrshv.dev";
    locations."/internal/authelia/authz" = authelia.authzLocation;
    locations."/" = {
      proxyPass = "http://127.0.0.1:${toString frontendPort}";
      proxyWebsockets = true;
      extraConfig = authelia.guard;
    };
  };
}
