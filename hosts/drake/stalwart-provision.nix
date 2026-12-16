{ config, lib, ... }:
let
  # Taken from a `stalwart-cli snapshot` of drake (2026-12-07): every setting
  # singleton and the objects we configure ourselves. Left to the database:
  # accounts (credentials), DKIM keys and certificates (Stalwart generates and
  # rotates them), roles (Stalwart's defaults, extended by upgrades), the
  # spam-filter ruleset (shipped and updated by Stalwart) and the store
  # backends (config.json). IDs are ours: "#<id>" references another object.
  #
  # When importing a new snapshot: sets and lists come out as maps
  # ({"x": true}, {"0": ...}) and must be arrays for the checker, and an
  # unset expression ({"else": "", "match": []}) is exported but rejected on
  # write ("Invalid value for property") — leave such fields out. Likewise
  # AcmeProvider.contact comes out as "mailto:…" but must be a bare address.
  objects = lib.importJSON ./stalwart-provision/objects.json;
  singletons = lib.importJSON ./stalwart-provision/singletons.json;

  # Secrets reach Stalwart as files: services.stalwart.credentials loads them
  # into the unit, and the plan points at them ({ "@type" = "File"; ... }).
  credential = name: {
    "@type" = "File";
    filePath = "/run/credentials/stalwart.service/${name}";
  };
in
{
  sops.secrets = {
    # A Stalwart API key (web admin > API keys) with the permissions to read
    # and change settings. Used only by stalwart-provision.service.
    "stalwart/provision-api-key" = { };
    # The raw Cloudflare API token Stalwart's DNS automation and ACME DNS-01
    # use (not the KEY=value env file the host's own ACME uses).
    "stalwart/cloudflare-token" = { };
    # The password of the SMTP2GO SMTP user that every outbound message is
    # relayed through (route "smtp2go" below).
    "stalwart/smtp2go-password" = { };
  };

  services.stalwart.credentials = {
    cloudflare-token = config.sops.secrets."stalwart/cloudflare-token".path;
    smtp2go-password = config.sops.secrets."stalwart/smtp2go-password".path;
  };

  services.stalwart.provision = {
    enable = true;
    # The AGPL3/SEL binary (./stalwart.nix): check against the full schema.
    enterprise = true;
    # The http listener, loopback only (below).
    urls = [ "http://127.0.0.1:8080" ];
    timeout = 300;
    apiKeyFile = config.sops.secrets."stalwart/provision-api-key".path;

    singletons = lib.recursiveUpdate singletons {
      # Failed-login bans last a day. Was null (undocumented), which kept the
      # office IP locked out after a misconfigured vdirsyncer.
      Security.authBanPeriod = 24 * 60 * 60 * 1000;
    };

    # Upsert only: create or update these, never delete what isn't listed.
    objects = lib.mapAttrs (_: set: { scope = null; } // set) (
      lib.updateManyAttrsByPath [
        {
          # Web admin and the provisioning API: loopback only, reached over
          # `ssh -L 8080:127.0.0.1:8080 drake`. Was [::]:8080, kept private by
          # the firewall alone. (Replaced, not merged: bind is a set.)
          path = [
            "NetworkListener"
            "objects"
            "networklistener-http"
            "bind"
          ];
          update = _: [ "127.0.0.1:8080" ];
        }
        {
          path = [
            "DnsServer"
            "objects"
            "dnsserver-cloudflare"
            "secret"
          ];
          update = _: credential "cloudflare-token";
        }
        {
          # The snapshot exports the relay's login as { "@type" = "None"; },
          # and provisioning that wiped it: SMTP2GO then refused every
          # outbound message with "550 relay access denied".
          path = [
            "MtaRoute"
            "objects"
            "mtaroute-smtp2go"
            "auth"
          ];
          update = _: {
            "@type" = "Basic";
            username = "unsent2384";
            secret = credential "smtp2go-password";
          };
        }
      ] objects
    );
  };
}
