# Units the nightly restic backup stops while it runs (./restic.nix), and what
# each takes down with it. Plain data, not a module: restic.nix stops the
# units, and drake's monitoring (../drake/monitoring.nix) reads the vhosts and
# scrape jobs to hold back the alerts that outage would raise, and only those.
[
  {
    unit = "navidrome.service"; # /var/lib/navidrome/navidrome.db
    vhosts = [ "music.agrshv.dev" ];
  }
  {
    unit = "wrtagweb.service"; # /var/lib/wrtag/wrtag.db
    vhosts = [ "wrtag.agrshv.dev" ];
  }
  {
    # /var/lib/paperless/celerybeat-schedule.db; the web UI goes down with it.
    unit = "paperless-scheduler.service";
    vhosts = [ "docs.agrshv.dev" ];
  }
  {
    unit = "jellyfin.service"; # /var/lib/jellyfin/data/{jellyfin,library}.db
    vhosts = [ "jellyfin.agrshv.dev" ];
  }
  {
    unit = "kavita.service"; # /var/lib/kavita/config/kavita.db
    vhosts = [ "books.agrshv.dev" ];
  }
  {
    unit = "bazarr.service"; # /var/lib/bazarr/db/bazarr.db
    vhosts = [ "bazarr.agrshv.dev" ];
  }
  {
    unit = "home-assistant.service"; # /var/lib/hass/home-assistant_v2.db (history)
    vhosts = [ "home.agrshv.dev" ];
    jobs = [ "hass" ];
  }
  {
    # Not SQLite, but the same problem: url-watches.json and the snapshots.
    unit = "changedetection-io.service"; # /var/lib/changedetection-io
    vhosts = [ "changes.agrshv.dev" ];
  }
]
