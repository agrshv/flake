{
  config,
  pkgs,
  authelia,
  ...
}:
let
  cfg = config.services.firefly-iii;
  domain = "money.agrshv.dev";
  appKey = "${cfg.dataDir}/app-key";

  # Laravel's APP_KEY: encrypts sessions, 2FA secrets and the like. Made once
  # on the box and kept in dataDir (restic, ./restic.nix) rather than in sops:
  # nothing outside this host ever needs it.
  makeAppKey = pkgs.writeShellScript "firefly-iii-app-key" ''
    set -eu
    if [ ! -s ${appKey} ]; then
      umask 077
      printf 'base64:%s\n' "$(head -c 32 /dev/urandom | base64)" > ${appKey}
    fi
  '';

  # Every request Authelia lets through reaches Firefly as this one user, so
  # both of us see and edit the same books: Firefly can't share an
  # administration between users yet. The first login creates the user (as
  # owner). Firefly keys users by email, hence the address form; nothing is
  # ever mailed to it.
  householdUser = "household@agrshv.dev";
in
{
  # Household budget: KZT salary, the monthly EUR buy for the relocation fund
  # (a piggy bank on the EUR account), gifts. Behind Authelia, group `budget`
  # only (./authelia.nix); Firefly's own login is off (remote_user_guard).
  services.firefly-iii = {
    enable = true;
    enableNginx = true;
    virtualHost = domain;
    # Single user and a handful of page loads a day: spawn workers on demand
    # instead of keeping the module's two to four idle ones around.
    poolConfig = {
      pm = "ondemand";
      "pm.max_children" = 8;
      "pm.process_idle_timeout" = "60s";
    };
    settings = {
      APP_ENV = "production";
      APP_KEY_FILE = appKey;
      TZ = config.time.timeZone;

      # Shared cluster (./postgresql.nix), peer auth over /run/postgresql:
      # php-fpm runs as firefly-iii, which maps to the role below.
      DB_CONNECTION = "pgsql";
      DB_DATABASE = "firefly-iii";
      DB_USERNAME = "firefly-iii";

      # Trust the user nginx hands over (fastcgi_param below) instead of
      # Firefly's own password login. Logging out goes to Authelia's.
      AUTHENTICATION_GUARD = "remote_user_guard";
      AUTHENTICATION_GUARD_HEADER = "REMOTE_USER";
      CUSTOM_LOGOUT_URL = "https://auth.agrshv.dev/logout";
    };
  };

  # The setup oneshot builds Laravel's config cache, which bakes APP_KEY in, so
  # the key has to exist before it runs. It runs as firefly-iii, the dataDir
  # owner.
  systemd.services.firefly-iii-setup.serviceConfig.ExecStartPre = [ makeAppKey ];

  # Firefly formats money with setlocale(LC_MONETARY, "<lang>.UTF-8"). glibc
  # only finds NixOS' locales through LOCALE_ARCHIVE, which systemd hands to
  # php-fpm but php-fpm strips from its workers (clear_env), so every locale
  # failed ("unable to format monetary amounts"). Russian for the UI language.
  services.phpfpm.pools.firefly-iii.phpEnv.LOCALE_ARCHIVE =
    "${config.i18n.glibcLocales}/lib/locale/locale-archive";
  i18n.extraLocales = [ "ru_RU.UTF-8/UTF-8" ];

  services.postgresql = {
    ensureDatabases = [ "firefly-iii" ];
    ensureUsers = [
      {
        name = "firefly-iii";
        ensureDBOwnership = true;
      }
    ];
  };

  # The module's vhost serves PHP over FastCGI, so Authelia's guard (written
  # for proxy_pass) is spliced in by hand: auth_request on both locations, and
  # the identity as a FastCGI param, which PHP sees as $_SERVER['REMOTE_USER'].
  # A client can't forge that one: request headers arrive as HTTP_*.
  services.nginx.virtualHosts.${domain} = {
    forceSSL = true;
    useACMEHost = "agrshv.dev";
    locations = {
      "/internal/authelia/authz" = authelia.authzLocation;
      "/".extraConfig = ''
        auth_request /internal/authelia/authz;
        error_page 401 =302 https://auth.agrshv.dev/?rd=$scheme://$http_host$request_uri;
      '';
      "~ \\.php$".extraConfig = ''
        auth_request /internal/authelia/authz;
        error_page 401 =302 https://auth.agrshv.dev/?rd=$scheme://$http_host$request_uri;
        fastcgi_param REMOTE_USER ${householdUser};
      '';
    };
  };
}
