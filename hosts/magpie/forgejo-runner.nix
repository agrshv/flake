{
  config,
  lib,
  pkgs,
  ...
}:
let
  # The runner created in Forgejo (see Registration below); its name there is
  # only a label.
  runnerUuid = "09ecddc2-a4e6-400c-b12c-fa5ebc4753e7";
in
{
  # Forgejo Actions runner (forgejo-runner, the maintained `act` fork). Registers
  # against the local Forgejo at git.agrshv.dev and runs workflow jobs in
  # ephemeral containers via podman's docker-compatible socket. Actions
  # themselves are enabled in ./forgejo.nix (services.forgejo.settings.actions).
  #
  # The runner reaches Forgejo over the public HTTPS URL (not http://127.0.0.1:3001)
  # so the server URL injected into jobs — used by actions/checkout to clone from
  # inside the job container — resolves the same way everywhere. The KZ GeoIP gate
  # in ./nginx.nix passes because the host's own egress IP is in Kazakhstan.
  #
  # ── Registration ────────────────────────────────────────────────────────────
  # The runner authenticates with a UUID + token pair; the NixOS 26.11 module
  # doesn't register runners. Site admin → Actions → Runners → "Create new
  # runner" shows a new pair once:
  #   • `uuid` goes in runnerUuid above (not secret);
  #   • `token` goes in sops as the bare token:
  #        sops secrets/magpie.yaml   →   forgejo-runner: token: <token>
  # The token is 40 hex characters. Not a *registration* token (43 base64url
  # characters, may contain `_`/`-`): the runner rejects that one with "token
  # contains invalid characters".
  # ────────────────────────────────────────────────────────────────────────────

  # Named after the instance attribute below: `instances.home` produces
  # forgejo-runner-home.service. Keep the two in step — a stale name here fails
  # silently, leaving a new token undeployed until something else restarts it.
  sops.secrets."forgejo-runner/token".restartUnits = [ "forgejo-runner-home.service" ];

  # Container runtime for job execution. The runner module sees podman and the
  # docker labels, points DOCKER_HOST at podman's socket and adds the runner to
  # the `podman` group. Rootful is fine — this is a headless single-user box.
  virtualisation.podman = {
    enable = true;
    # Weekly. `--all` also drops tagged images no container uses: plain
    # prune only takes untagged ones, so images of removed services stayed
    # (15 GB by 2026-12). Job images are pulled again on the next run.
    autoPrune = {
      enable = true;
      flags = [ "--all" ];
    };
    defaultNetwork.settings.dns_enabled = true;
    # podman 5.8.7/5.8.8 (buildah 1.43.4) refuse archive copies through an
    # absolute symlink, and Debian images ship /var/run -> /run, where the
    # runner copies every action: "statat var/run/act/...: path escapes from
    # parent". Fixed in 5.8.9 (buildah 1.43.5), which nixpkgs doesn't have
    # yet; podman-container-tools/podman#29805. Drops out by itself once it
    # does.
    package = lib.mkIf (lib.versionOlder pkgs.podman.version "5.8.9") (
      pkgs.podman.overrideAttrs {
        version = "5.8.9";
        src = pkgs.fetchFromGitHub {
          owner = "podman-container-tools";
          repo = "podman";
          tag = "v5.8.9";
          hash = "sha256-nIWwG5QyIent0vJtEm8zDQLbqfTZmD4oKMbf2N5r2wA=";
        };
      }
    );
  };
  # Containers' aardvark-dns forwards to the host's resolv.conf by default.
  # When that was NetBird's resolver, it answered plain (non-EDNS) queries
  # with uncompressed responses over 512 bytes and no TC bit — 588 bytes for
  # registry.npmjs.org AAAA — which aardvark drops, so musl images (job
  # containers) failed with EAI_AGAIN. Pinned since: blocky (./blocky.nix)
  # compresses and stays well under, and answers git.agrshv.dev itself for
  # actions/checkout;
  # Cloudflare is the fallback if blocky is down.
  virtualisation.containers.containersConf.settings.containers.dns_servers = [
    "192.168.88.23"
    "1.1.1.1"
  ];

  # The runner declares itself to https://git.agrshv.dev as it starts. At boot
  # and on deploys it raced Forgejo and nginx, got a 502 and failed (alerting)
  # until Forgejo was up. Forgejo is Type=notify, so ordering after it waits
  # until it is actually serving.
  systemd.services.forgejo-runner-home = {
    # The module only lifts noexec for the symlinked path; host jobs run
    # scripts from host.workdir_parent below, under the resolved one.
    serviceConfig.ExecPaths = [ "/var/lib/private/forgejo-runner/home" ];
    # nix.nixPath reaches login sessions as $NIX_PATH, not nix.conf, so
    # without this `import <nixpkgs>` (shell.nix) fails in host jobs.
    environment.NIX_PATH = lib.concatStringsSep ":" config.nix.nixPath;
    after = [
      "forgejo.service"
      "nginx.service"
    ];
    wants = [
      "forgejo.service"
      "nginx.service"
    ];
  };

  services.forgejo-runner.instances.home = {
    enable = true;
    settings = {
      server.connections.default = {
        url = "https://git.agrshv.dev";
        uuid = runnerUuid;
      };
      runner = {
        # "<label>:docker://<image>" — a job's `runs-on: <label>` runs in that
        # image. `nix` runs on the host instead (below).
        labels = [
          "ubuntu-latest:docker://node:24-bookworm"
          "docker:docker://node:24-bookworm"
          "nix:host"
        ];
        # Two jobs at once, so a long resume build doesn't hold up a deploy.
        capacity = 2;
      };
      # Host jobs' workspaces, by their real path. DynamicUser makes
      # /var/lib/forgejo-runner a symlink into /var/lib/private, and git sees
      # the repo at the resolved path, so the includeIf.gitdir rule through
      # which actions/checkout v6+ passes its credentials (written with the
      # symlinked $HOME/.cache/act default) never matched: "could not read
      # Username for 'https://git.agrshv.dev'".
      host.workdir_parent = "/var/lib/private/forgejo-runner/home/.cache/act";
    };
    # `runs-on: nix` jobs run directly on magpie as the runner's
    # DynamicUser, talking to the system nix-daemon: they share its store, so
    # evaluations and builds are cached between runs instead of starting from
    # an empty container each time. Not a real isolation step down — the
    # runner is in the `podman` group, which is root-equivalent anyway — and
    # only the private repos on this instance can run jobs. NIX_PATH (set on
    # the service above) makes `nix-shell` use the system nixpkgs. nodejs
    # runs JavaScript actions such as actions/checkout. openssh lets nix fetch
    # the flake's private git+ssh inputs (.forgejo/workflows in the flake), and
    # jq builds API payloads.
    hostPackages = with pkgs; [
      bash
      coreutils
      curl
      findutils
      gawk
      git
      gnugrep
      gnused
      jq
      config.nix.package # the client matching the daemon
      nodejs
      openssh
    ];
    secrets.server.connections.default.token_url = config.sops.secrets."forgejo-runner/token".path;
  };
}
