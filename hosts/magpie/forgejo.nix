{ config, pkgs, ... }:
{
  # Password of the `git@agrshv.dev` Stalwart account Forgejo sends mail as.
  sops.secrets."forgejo/smtp-password".restartUnits = [ "forgejo.service" ];

  # Self-hosted git forge (Gitea fork). Single-user instance reachable at
  # git.agrshv.dev over HTTPS, with git-over-SSH on the host's OpenSSH (port
  # 22). Forgejo runs as the `forgejo` user (login shell enabled by the module)
  # and writes forced-command entries into its own authorized_keys; the module
  # also adds `AcceptEnv GIT_PROTOCOL` to sshd. So clone URLs are
  # `forgejo@git.agrshv.dev:owner/repo.git`.
  services.forgejo = {
    enable = true;

    # The current stable release, not the module's default forgejo-lts. Each
    # stable is supported for ~3 months and nixpkgs moves to the next major
    # (18 in Jan 2027) in a regular `nix flake update`, so read Forgejo's
    # release notes when this jumps a major. Database migrations are one-way:
    # going back means restoring the restic snapshot (pg dump + /var/lib/forgejo).
    package = pkgs.forgejo;

    # Use the local PostgreSQL that's already running. createDatabase (default
    # true) provisions the `forgejo` role + db and authenticates over the unix
    # socket via peer auth — no password/secret to manage.
    database.type = "postgres";

    settings = {
      server = {
        DOMAIN = "git.agrshv.dev";
        ROOT_URL = "https://git.agrshv.dev/";
        # Behind nginx only. 3000 is taken by paperless's gotenberg sidecar.
        HTTP_ADDR = "127.0.0.1";
        HTTP_PORT = 3001;
        # Use the host's OpenSSH on 22 (the module default: built-in server off,
        # SSH_PORT 22). Stated explicitly for clarity.
        SSH_PORT = 22;
      };
      service = {
        DISABLE_REGISTRATION = true;
        DISABLE_HTTP_GIT = true;
        REQUIRE_SIGNIN_VIEW = true;
        # Sign in through Authelia only (two-factor, see authelia.nix): no
        # password form, and no username:password on the API. Access tokens
        # and the Actions job token (actions/checkout) are checked separately
        # and keep working. Break-glass while Authelia is down: git over SSH
        # still works, and `sudo -u forgejo forgejo admin user …` on the host,
        # or flip ENABLE_INTERNAL_SIGNIN back.
        ENABLE_INTERNAL_SIGNIN = false;
        ENABLE_BASIC_AUTHENTICATION = false;
        # Registers Forgejo's mail notifier, which is also what emails failed
        # Actions jobs (see mailer below), not only issue/PR notifications.
        # To get only the job failures: user Settings → Account → Email
        # notifications → "Only on mention" (only "Disabled" stops those).
        ENABLE_NOTIFY_MAIL = true;
      };
      repository = {
        FORCE_PRIVATE = true;
        DEFAULT_BRANCH = "master";
      };
      # Forgejo Actions (Gitea-Actions-compatible CI). The runner that actually
      # executes jobs lives in ./forgejo-runner.nix; this just turns the feature
      # on so runners can register and `.forgejo/workflows/*` files are picked up.
      #
      # A bare `uses: owner/action@ref` is fetched from GitHub, as on GitHub,
      # rather than Forgejo's data.forgejo.org mirror, which lacks most actions
      # (cachix/install-nix-action, …) and can trail pinned SHAs. Forgejo's own
      # actions are still reachable by full URL (https://code.forgejo.org/…).
      actions = {
        ENABLED = true;
        DEFAULT_ACTIONS_URL = "https://github.com";
      };
      # Forgejo's default session provider is in-memory, so every service
      # restart logged everyone out. Keep sessions in PostgreSQL instead, and
      # make them last longer: OAuth logins via Authelia don't set the
      # "remember me" cookie, so the session is all there is.
      session = {
        PROVIDER = "db";
        COOKIE_SECURE = true;
        SESSION_LIFE_TIME = 30 * 86400; # 30 days
      };
      # OAuth2/OIDC login via Authelia. This only configures client behaviour;
      # the authentication source itself lives in Forgejo's DB (no app.ini key
      # for it), so add it once via Site Administration → Authentication
      # Sources → OAuth2 (provider: OpenID Connect), or:
      #   forgejo admin auth add-oauth --name Authelia --provider openidConnect \
      #     --key forgejo --secret '<plaintext>' \
      #     --auto-discover-url https://auth.agrshv.dev/.well-known/openid-configuration \
      #     --scopes openid --scopes email --scopes profile
      # The source name ("Authelia", case-sensitive) must match the last
      # segment of the redirect_uri in authelia.nix.
      oauth2_client = {
        ENABLE_AUTO_REGISTRATION = true;
        ACCOUNT_LINKING = "auto";
        USERNAME = "preferred_username";
        UPDATE_AVATAR = true;
      };
      # Mail through Stalwart on drake (hosts/drake/stalwart.nix) over implicit
      # TLS. Sends issue/PR notifications and, for workflows that set
      # `enable-email-notifications: true`, failed Actions jobs: to whoever
      # triggered the run, or the repo owner for scheduled runs. The `git`
      # account lives in Stalwart's own database (web admin), not in Nix; its
      # password is the sops secret below.
      mailer = {
        ENABLED = true;
        PROTOCOL = "smtps";
        SMTP_ADDR = "mail.agrshv.dev";
        SMTP_PORT = 465;
        USER = "git@agrshv.dev";
        FROM = "Forgejo <git@agrshv.dev>";
      };
    };
    secrets.mailer.PASSWD = config.sops.secrets."forgejo/smtp-password".path;
  };

  services.nginx.virtualHosts."git.agrshv.dev" = {
    forceSSL = true;
    useACMEHost = "agrshv.dev";
    locations."/".proxyPass = "http://127.0.0.1:3001";
    # The global 10m cap (nginx.nix) would 413 release attachments, LFS
    # objects and package uploads.
    extraConfig = ''
      client_max_body_size 1g;
    '';
  };
}
