{ config, ... }:
{
  # Plaintext of the Authelia `miniflux` client secret (./authelia.nix).
  sops.secrets."miniflux/oidc-secret".restartUnits = [ "miniflux.service" ];

  services.miniflux = {
    enable = true;
    config = {
      CREATE_ADMIN = false;
      BASE_URL = "https://news.agrshv.dev";

      # Log in through Authelia (OIDC, two-factor). No account is created on
      # first login: link the existing user once under Settings → "Link my
      # OpenID Connect account". The password login stays, and API keys for
      # reader apps are unaffected.
      OAUTH2_PROVIDER = "oidc";
      OAUTH2_OIDC_PROVIDER_NAME = "Authelia";
      OAUTH2_OIDC_DISCOVERY_ENDPOINT = "https://auth.agrshv.dev";
      OAUTH2_CLIENT_ID = "miniflux";
      OAUTH2_CLIENT_SECRET_FILE = "/run/credentials/miniflux.service/oidc-secret";
      OAUTH2_REDIRECT_URL = "https://news.agrshv.dev/oauth2/oidc/callback";
      OAUTH2_USER_CREATION = 0;
    };
  };

  # DynamicUser: hand the root-owned sops file over as a credential.
  systemd.services.miniflux.serviceConfig.LoadCredential = [
    "oidc-secret:${config.sops.secrets."miniflux/oidc-secret".path}"
  ];

  services.nginx.virtualHosts."news.agrshv.dev" = {
    forceSSL = true;
    useACMEHost = "agrshv.dev";
    locations."/".proxyPass = "http://127.0.0.1:8080";
  };
}
