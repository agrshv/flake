{
  # Shell history in SQLite, synced end-to-end encrypted through magpie
  # (hosts/magpie/atuin.nix). The first machine registers (see there) and
  # keeps the output of `atuin key` in Bitwarden; every other machine runs
  # `atuin login -u <user>` with it. Then `atuin import auto` and `atuin sync`. Fish integration comes from home.shell.enableFishIntegration.
  programs.atuin = {
    enable = true;
    # Ctrl-R only; the up arrow keeps fish's own prefix search.
    flags = [ "--disable-up-arrow" ];
    settings = {
      sync_address = "https://atuin.agrshv.dev";
      auto_sync = true;
      sync_frequency = "10m";
      # v2 sync: records, not whole-history diffs.
      sync.records = true;
      # Don't store commands that look like they carry secrets.
      secrets_filter = true;
    };
  };

  # Atuin owns Ctrl-R; fzf keeps Ctrl-T and Alt-C (./cli.nix).
  programs.fzf.historyWidget.command = "";
}
