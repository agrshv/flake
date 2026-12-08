{ config, pkgs, ... }:
let
  # home-server's own SSH host key, which git.agrshv.dev resolves to. Same pin
  # as .forgejo/actions/private-inputs; re-pin both from
  # `ssh-keyscan -t ed25519 git.agrshv.dev` if the host keys change.
  knownHosts = pkgs.writeText "renovate-known-hosts" ''
    git.agrshv.dev ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGEI3gbA7+yY1wMfK596ioH2gFR63XUKPCK7/p9MmZ73
  '';
in
{
  # Renovate for the repos on the home Forgejo (issue agrshv/flake#4). It runs
  # as the `renovate` bot user and only touches repos that have a
  # renovate.json (requireConfig, no onboarding PRs). To opt a repo in, add a
  # renovate.json that extends the shared preset
  # (`{"extends": ["local>agrshv/renovate-config"]}`, see that repo's
  # README) and give the bot write access. Failed runs alert through
  # ../common/ntfy-alerts.nix like every other unit.
  #
  # ── Setup (once) ──────────────────────────────────────────────────────────
  # 1. Bot user and its token in one go, on home-server. Forgejo has no bot
  #    account type, so it's a plain user; --restricted limits it to the repos
  #    it is explicitly added to. Renovate needs the full name and email set.
  #    The forgejo binary isn't on PATH; take the running service's:
  #      FJ=$(readlink -f /proc/$(systemctl show -P MainPID forgejo)/exe)
  #      cd /var/lib/forgejo && sudo -u forgejo "$FJ" --work-path /var/lib/forgejo \
  #        admin user create --username renovate --fullname 'Renovate Bot' \
  #        --email renovate@agrshv.dev --restricted --random-password \
  #        --must-change-password=false --access-token --access-token-name renovate \
  #        --access-token-scopes write:repository,write:issue,read:user,read:organization
  #    → sops secrets/home-server.yaml: renovate: forgejo-token: <printed token>
  #    Rotating: same "$FJ" with `admin user generate-access-token --username
  #    renovate --token-name <new name> --raw --scopes <as above>`; no CLI
  #    deletes the old one (the token API needs basic auth, which is off):
  #      sudo -u forgejo psql forgejo -c "DELETE FROM access_token WHERE name = '<old>'
  #        AND uid = (SELECT id FROM \"user\" WHERE lower_name = 'renovate')"
  # 2. Access: add `renovate` as a collaborator with write on each repo it
  #    manages (flake, jobscout, resume), read on the shared preset
  #    (renovate-config) and read on the private flake inputs (flake-work).
  #    Keep it off infra: its PR workflow gets the cloud credentials.
  # 3. GitHub token: fine-grained, public repositories read-only, no
  #    permissions. Renovate looks up every `github:` input and action there;
  #    unauthenticated it hits the 60/hour limit.
  #    → renovate: github-token: <token>
  # 4. SSH key for the private git+ssh inputs (`work`, `jobscout`):
  #      ssh-keygen -t ed25519 -N '' -C renovate -f renovate
  #    public half → the renovate user's SSH keys. The admin UI can't add keys
  #    to another user and the bot can't sign in, so use the admin API:
  #      jq -n --arg k "$(cat renovate.pub)" '{title: "renovate", key: $k}' |
  #        tea api --login git.agrshv.dev -X POST /admin/users/renovate/keys -d @-
  #    private half → renovate: ssh-key: |  (the whole file, as a block)
  # ──────────────────────────────────────────────────────────────────────────
  sops.secrets = {
    "renovate/forgejo-token" = { };
    "renovate/github-token" = { };
    "renovate/ssh-key" = { };
  };

  services.renovate = {
    enable = true;
    schedule = "*-*-* 05:00:00";
    credentials = {
      RENOVATE_TOKEN = config.sops.secrets."renovate/forgejo-token".path;
      RENOVATE_GITHUB_COM_TOKEN = config.sops.secrets."renovate/github-token".path;
    };
    # nix runs the flake.lock updates against the system daemon; git and
    # openssh fetch the private inputs. Renovate calls the package managers
    # from PATH (binarySource "global"), so npm (in nodejs) has to be here
    # to refresh package-lock.json: without it the lock-file step fails
    # with an empty "Artifact update problem" (agrshv/resume#4).
    runtimePackages = [
      config.nix.package
      pkgs.nodejs
      pkgs.openssh
    ];
    settings = {
      # Renovate runs `nix flake update` with a scrubbed environment (HOME,
      # PATH, LANG and a few of its own), so service-level `environment`
      # never reaches it: without these, ssh can't find the key or the pinned
      # host key and the private inputs fail with "Host key verification
      # failed". customEnvVariables is added to every child process; the
      # Forgejo/GitHub tokens stay out of them (unlike exposeAllEnv).
      customEnvVariables = {
        GIT_SSH_COMMAND = "ssh -i /run/credentials/renovate.service/ssh-key -o IdentitiesOnly=yes -o UserKnownHostsFile=${knownHosts}";
        # `import <nixpkgs>`-style evaluation, as for the runner's host jobs.
        NIX_PATH = builtins.concatStringsSep ":" config.nix.nixPath;
      };
      platform = "forgejo";
      endpoint = "https://git.agrshv.dev/api/v1";
      gitAuthor = "Renovate Bot <renovate@agrshv.dev>";
      autodiscover = true;
      autodiscoverFilter = [ "agrshv/*" ];
      onboarding = false;
      requireConfig = "required";
    };
  };

  systemd.services.renovate = {
    serviceConfig.LoadCredential = [
      "ssh-key:${config.sops.secrets."renovate/ssh-key".path}"
    ];
    # Reaches Forgejo through nginx, like the runner (./forgejo-runner.nix).
    after = [
      "forgejo.service"
      "nginx.service"
    ];
  };
}
