{ config, ... }:
{
  # OPENROUTER_API_KEY=<key>: a drake-only key with a monthly credit limit, so
  # a runaway loop can't drain the account.
  sops.secrets."jobscout/env" = { };

  # The scout itself lives in git.agrshv.dev/agrshv/jobscout (moved 2026-11-03);
  # this file keeps what depends on drake. It scores through OpenRouter
  # (Gemini 3.7 Flash on Vertex) since 2026-11-04, so ollama is off here: the
  # local qwen3:4b ranked his applications worse than chance.
  services.jobscout = {
    enable = true;
    # Loopback, like the alert units: no dependency on the cert or firewall.
    ntfyUrl = "http://127.0.0.1:2586/jobs";
    environmentFiles = [
      # NTFY_TOKEN of the `drake` publisher (see ./ntfy.nix).
      config.sops.secrets."ntfy/publish-env".path
      config.sops.secrets."jobscout/env".path
    ];
    # `ssh drake sudo jobscout-db list` without a password: Claude reads the
    # night's matches from here instead of him copying them out of ntfy.
    dbUsers = [ "agrshv" ];
    # 05:00 UTC = 10:00 Almaty: yesterday's German ads, read over breakfast.
    # Clear of postgresqlBackup (02:00) and restic (03:00).
    onCalendar = "*-*-* 05:00:00";
  };
}
