{ config, ... }:
{
  sops.secrets = {
    "restic/repository" = { };
    "restic/password" = { };
    "restic/env" = { };
  };

  services.restic.backups.drake = {
    initialize = true;

    # Same B2 bucket and secret layout as home-server (see its restic.nix),
    # under the `drake/` prefix, but with its own no-delete B2 key restricted
    # to that prefix and its own repo password: a compromised drake can't
    # read or touch home-server's backups. Off-box copy: Bitwarden, "drake restic".
    repositoryFile = config.sops.secrets."restic/repository".path;
    passwordFile = config.sops.secrets."restic/password".path;
    environmentFile = config.sops.secrets."restic/env".path;

    paths = [
      "/var/backup/postgresql" # nightly pg_dumpall (see ./postgresql.nix)
      "/var/lib/stalwart-v1" # the mail store — accounts, mail, certs, DKIM
      "/var/lib/stalwart" # the frozen 0.16 store, until 1.0 has proved itself
      "/var/lib/stalwart-migrate" # migration state: rollback needs it
      "/var/lib/netbird" # peer identity: keeps the overlay address across reinstalls
      "/var/lib/private/jobscout" # seen ads and his applied/skipped labels (DynamicUser, so the real path)
      "/etc/ssh" # host keys — known_hosts pins them
      "/var/lib/sops-nix" # post-quantum age key — sops decrypts with it
      "/var/lib/nixos" # uid/gid maps
      "/root"
    ];

    exclude = [ "/root/.cache" ];

    # Stalwart's RocksDB can't be copied while it writes (torn sst files), and
    # there is no dump tool short of the DB's own snapshots — stop the
    # container for the run, exactly like home-server pauses its sqlite
    # writers. Senders retry; a few quiet minutes at 03:00 cost nothing.
    backupPrepareCommand = ''
      systemctl stop podman-stalwart.service
    '';
    backupCleanupCommand = ''
      systemctl start podman-stalwart.service
    '';

    # Time-based retention, as on home-server (see the reasoning there).
    pruneOpts = [
      "--keep-within-daily 7d"
      "--keep-within-weekly 35d"
      "--keep-within-monthly 12m"
    ];

    # Verify the repo after each run: structural check + a random 5% of pack
    # data re-read, as on home-server.
    checkOpts = [ "--read-data-subset=5%" ];

    timerConfig = {
      OnCalendar = "*-*-* 03:00:00";
      Persistent = true;
      RandomizedDelaySec = "15min";
    };
  };

  systemd.services.restic-backups-drake = {
    onSuccess = [ "ntfy-ok@restic-backups-drake.service" ];
  };
}
