{ config, ... }:
let
  # Units whose on-disk SQLite databases are in the restic path set; paused
  # while the backup runs (see backupPrepareCommand below).
  sqliteServices = builtins.concatStringsSep " " [
    "navidrome.service" # /var/lib/navidrome/navidrome.db
    "wrtagweb.service" # /var/lib/wrtag/wrtag.db
    "paperless-scheduler.service" # /var/lib/paperless/celerybeat-schedule.db
    "jellyfin.service" # /var/lib/jellyfin/data/{jellyfin,library}.db
    "kavita.service" # /var/lib/kavita/config/kavita.db
    "bazarr.service" # /var/lib/bazarr/db/bazarr.db
    "home-assistant.service" # /var/lib/hass/home-assistant_v2.db (history)
    # Not SQLite, but the same problem: url-watches.json and the snapshots.
    "changedetection-io.service" # /var/lib/changedetection-io
  ];
in
{
  # Consistent SQL dumps of the whole Postgres cluster (pg_dumpall: immich,
  # paperless, miniflux, authelia, forgejo, vaultwarden, …)
  # so restic captures a coherent snapshot instead of a live, possibly-
  # inconsistent data directory. Dumps land in /var/backup/postgresql/all.sql.zstd.
  services.postgresqlBackup = {
    enable = true;
    compression = "zstd";
    startAt = "*-*-* 02:00:00";
  };

  sops.secrets = {
    "restic/repository" = { };
    "restic/password" = { };
    "restic/env" = { };
  };

  services.restic.backups.magpie = {
    # Create the repo on first run if it doesn't exist yet.
    initialize = true;

    # Credentials come from secrets/magpie.yaml. Backblaze B2 via its
    # S3-compatible API (not the native b2: backend):
    #   restic/repository : repo URL, e.g.
    #       "s3:https://s3.us-west-004.backblazeb2.com/my-bucket/home-server"
    #       (use the endpoint host B2 shows for the bucket; region varies)
    #   restic/password   : the repo encryption password, this host's own
    #   restic/env        : S3 creds — this host's own B2 application key, e.g.
    #                         AWS_ACCESS_KEY_ID=<keyID>
    #                         AWS_SECRET_ACCESS_KEY=<applicationKey>
    # The key is restricted to the bucket and the `home-server/` prefix (the
    # host's name when the repo was made; the prefix stays), with
    # listBuckets,listFiles,readFiles,writeFiles and no deleteFiles (made with
    # `b2 key create`; the web UI's "Read and Write" includes delete). Over S3,
    # restic only hides files, so a compromised host can hide its backups but
    # not destroy them: the bucket's lifecycle keeps hidden versions 90 days,
    # and the Backblaze account (2FA) can un-hide them.
    # Keep an off-box copy of all three (Bitwarden, "home-server restic"):
    # recovering the box needs them before sops can be of any help.
    repositoryFile = config.sops.secrets."restic/repository".path;
    passwordFile = config.sops.secrets."restic/password".path;
    environmentFile = config.sops.secrets."restic/env".path;

    # NOTE: restic does not follow symlinks. Services with DynamicUser=true
    # (forgejo-runner, prowlarr, seerr) expose /var/lib/<name> only as a symlink
    # into /var/lib/private/<name> — always list the real path, or the snapshot
    # contains a 0-byte link and nothing else.
    paths = [
      # Database dumps
      "/var/backup/postgresql" # all Postgres DBs (see services.postgresqlBackup)

      # Bulk user data
      "/var/lib/immich" # photo/video originals + in-flight uploads
      "/var/lib/navidrome" # music library + navidrome.db
      "/var/lib/paperless" # document archive, originals, search index
      "/var/lib/forgejo" # git repositories, LFS, generated app secrets
      "/var/lib/vaultwarden" # attachments, Sends, and rsa_key.pem (signs client JWTs)
      "/var/lib/wrtag" # import queue db
      "/var/lib/jellyfin" # users, watch history/resume state, library settings
      "/var/lib/kavita" # books (library/), kavita.db: users, reading progress
      # Firefly III's books are in Postgres (dumped above); this keeps its
      # app-key (sessions, 2FA secrets), OAuth keys and attachments.
      "/var/lib/firefly-iii"
      # Media stack config; Sonarr, Radarr, Prowlarr and Seerr keep their
      # databases in Postgres (dumped above). The library itself in /data is not
      # backed up — it is re-downloadable and would dwarf everything else.
      "/var/lib/sonarr" # config.xml
      "/var/lib/radarr" # config.xml
      "/var/lib/private/prowlarr" # config.xml
      "/var/lib/private/seerr" # settings.json: Jellyfin/Sonarr/Radarr connections
      "/var/lib/bazarr" # bazarr.db, provider credentials
      "/var/lib/qBittorrent" # torrent resume data
      "/var/lib/slskd" # slskd's databases (transfers, searches, shares cache)
      "/var/lib/albums-1001" # which daily albums were already fetched
      "/var/lib/hass" # Home Assistant: devices, automations, history
      # Zigbee2MQTT: coordinator_backup.json (the network, restorable onto a
      # replacement coordinator), the device database, devices.yaml.
      "/var/lib/zigbee2mqtt"
      "/var/lib/changedetection-io" # watches, their history and settings

      # Secrets / identity that can't be regenerated
      "/var/lib/authelia-main" # storage-encryption-key, jwt/session secrets, OIDC key, users.yml
      "/var/lib/bulwark" # admin config + password hash from the setup wizard
      # Tailnet node identity: a restore rejoins as the same node and address
      # (../common/tailnet.nix) without a new key from drake.
      "/var/lib/tailscale"
      # Runner state; its uuid is in ./forgejo-runner.nix and its token in sops.
      "/var/lib/private/forgejo-runner"
      # The MikroTik's nightly exports, its SSH key and pinned host key
      # (./router-backup.nix).
      "/var/lib/private/router-backup"
      "/root" # anything left out-of-band; service creds now live in sops
      "/etc/ssh" # host keys — Forgejo clone URLs pin them
      "/var/lib/sops-nix" # post-quantum age key — sops decrypts with it
      "/var/lib/nixos" # uid/gid maps — restored files must land on the same numeric ids
    ];

    exclude = [
      # Regenerable caches — immich rebuilds these from originals, no need to ship them off-site.
      "/var/lib/immich/thumbs"
      "/var/lib/immich/encoded-video"
      "/var/lib/navidrome/cache"
      # Re-fetched from the metadata providers on the next library scan.
      "/var/lib/jellyfin/metadata"
      "/var/lib/jellyfin/log"
      # Kavita's own nightly db backups duplicate kavita.db; the rest is scratch.
      "/var/lib/kavita/config/backups"
      "/var/lib/kavita/config/cache"
      "/var/lib/kavita/config/logs"
      "/var/lib/kavita/config/temp"
      "/var/lib/sonarr/logs"
      "/var/lib/radarr/logs"
      "/var/lib/private/prowlarr/logs"
      "/var/lib/private/prowlarr/Definitions" # re-fetched indexer definitions
      "/var/lib/private/seerr/logs"
      "/var/lib/bazarr/log"
      # In-flight Soulseek transfers; finished albums move into the library.
      "/var/lib/slskd/downloads"
      "/var/lib/slskd/incomplete"
      "/var/lib/slskd/logs"
      "/var/lib/vaultwarden/icon_cache"
      "/var/lib/firefly-iii/cache" # compiled config/routes, rebuilt by its setup unit
      "/var/lib/firefly-iii/storage/logs"
      "/var/lib/private/forgejo-runner/home/.cache" # job workspaces, fetched actions
      # HA's own backup tarballs duplicate the rest of /var/lib/hass.
      "/var/lib/hass/backups"
      "/var/lib/hass/tts" # cached speech, re-rendered on demand
      "/root/.cache"
    ];

    # Several services keep SQLite databases inside the paths above
    # (navidrome.db, wrtag.db, paperless' celerybeat schedule). Restic copies
    # files live with no filesystem snapshot, so a write landing mid-read would
    # leave a torn copy. Stop those writers for the duration of the run and bring
    # them back afterwards — the cleanup hook runs even if the backup fails.
    # (Postgres is not affected: it is captured via pg_dumpall, which is
    # consistent by itself.)
    backupPrepareCommand = ''
      systemctl stop ${sqliteServices}
    '';
    backupCleanupCommand = ''
      systemctl start ${sqliteServices}
    '';

    # Time-based, not count-based: restic's "Security considerations in
    # append-only mode" — a host that can add snapshots could push junk ones
    # to make --keep-daily N drop the real ones; --keep-within-* keeps both
    # (and skips future-dated snapshots). The hosts' B2 keys can't delete
    # anyway: prune only hides, and the bucket keeps hidden versions 90 days.
    pruneOpts = [
      "--keep-within-daily 7d"
      "--keep-within-weekly 35d"
      "--keep-within-monthly 12m"
      # One-off snapshots of data taken off the box, kept until deleted by
      # hand (`restic-magpie forget <id>`). So far: /var/lib/romm, the
      # ROMs and saves left when RomM was removed (2026-12).
      "--keep-tag archive"
      # The repo only ever holds this box, so drop restic's default grouping
      # by hostname: snapshots taken as home-server (before the rename) and
      # as magpie are one history, pruned together.
      "--group-by paths"
    ];

    # Verify the repository after each backup (a non-empty checkOpts flips the
    # module's runCheck default to true). Structural check plus a random 5% of
    # pack data re-downloaded and re-hashed per run, so silent repo corruption
    # surfaces within days instead of on restore day. ~5%/day of B2 egress
    # stays well inside Backblaze's free tier (3x stored data per month).
    checkOpts = [ "--read-data-subset=5%" ];

    timerConfig = {
      # Run after the DB dumps (02:00). Persistent catches up after downtime.
      OnCalendar = "*-*-* 03:00:00";
      Persistent = true;
      RandomizedDelaySec = "15min";
    };
  };

  # Idle CPU and I/O priority (mq-deadline on magpie's SSD honours I/O
  # classes). A run with no matching parent snapshot (a new path or host name)
  # re-reads all ~115 GiB for 1.5 hours, and at normal priority that starved
  # Postgres: row-lock waits ran past the clients' timeouts, and radarr,
  # sonarr and Forgejo logged cancelled statements all through it
  # (2026-12-03/05/06/12/16).
  systemd.services.restic-backups-magpie.serviceConfig = {
    Nice = 19;
    CPUSchedulingPolicy = "idle";
    IOSchedulingClass = "idle";
  };
}
