{
  config,
  lib,
  pkgs,
  ...
}:
let
  # TODO before deploying 26.11: `uuid` from /var/lib/gitea-runner/home/.runner
  # on home-server (see Registration below).
  runnerUuid = "00000000-0000-0000-0000-000000000000";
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
  # The runner authenticates with a UUID + token pair, not a registration
  # token (the NixOS 26.11 module doesn't register runners). The existing
  # pair is in /var/lib/gitea-runner/home/.runner on the host, written when
  # the old gitea-actions-runner module registered it:
  #   • `uuid` goes in runnerUuid above (not secret);
  #   • `token` goes in sops as the bare token, without the old `TOKEN=`:
  #        sops secrets/home-server.yaml   →   forgejo-runner: token: <token>
  # For a fresh runner, Site admin → Actions → Runners → "Create new runner"
  # shows a new pair once.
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
    autoPrune.enable = true;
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
  # Containers' aardvark-dns forwards to the host's resolv.conf by default,
  # which is NetBird's resolver. That one answers plain (non-EDNS) queries with
  # uncompressed responses over 512 bytes and no TC bit — 588 bytes for
  # registry.npmjs.org AAAA — which aardvark drops, so musl images (job
  # containers) fail with EAI_AGAIN. Blocky (./blocky.nix) compresses and
  # stays well under, and answers git.agrshv.dev itself for actions/checkout;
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
      # "<label>:docker://<image>" — a job's `runs-on: <label>` runs in that image.
      runner.labels = [
        "ubuntu-latest:docker://node:20-bookworm"
        "docker:docker://node:20-bookworm"
      ];
    };
    secrets.server.connections.default.token_url = config.sops.secrets."forgejo-runner/token".path;
  };
}
