{ config, ... }:
{
  # Plaintext of the Authelia `immich` client secret (./authelia.nix). The
  # module reads it as root at start (`_secret` below), so root may own it.
  sops.secrets."immich/oidc-secret".restartUnits = [ "immich-server.service" ];

  services.immich = {
    enable = true;

    settings = {
      backup.database.enabled = false;

      # Log in through Authelia (OIDC, two-factor), on the web and in the
      # mobile app. autoRegister is off: OIDC logins attach to the existing
      # user with the same email, or link it under Account Settings → OAuth.
      # The password login stays as a way in if Authelia is down.
      oauth = {
        enabled = true;
        issuerUrl = "https://auth.agrshv.dev/.well-known/openid-configuration";
        clientId = "immich";
        clientSecret._secret = config.sops.secrets."immich/oidc-secret".path;
        tokenEndpointAuthMethod = "client_secret_post";
        scope = "openid email profile";
        buttonText = "Login with Authelia";
        autoRegister = false;
        autoLaunch = false;
        mobileOverrideEnabled = false;
      };
    };
  };

  services.nginx.virtualHosts."immich.agrshv.dev" = {
    forceSSL = true;
    useACMEHost = "agrshv.dev";
    locations."/" = {
      proxyPass = "http://[::1]:${toString config.services.immich.port}";
      proxyWebsockets = true;
      recommendedProxySettings = true;
      extraConfig = ''
        client_max_body_size 50000M;
        proxy_read_timeout   600s;
        proxy_send_timeout   600s;
        send_timeout         600s;
      '';
    };
  };
}
