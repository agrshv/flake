{
  config,
  pkgs-unstable,
  authelia,
  ...
}:
let
  # 0.34 ahead of nixpkgs, which still ships 0.33. It needs go 1.27 while
  # unstable's own wrtag builds with 1.26, hence the buildGoModule swap. What it
  # brings here: 503s are retried (up to 5x, 1-4s backoff, honouring
  # Retry-After) where 0.33 only retried 429. The upstream commit says
  # "musicbrainz", but the retry sits on http.DefaultTransport, which the
  # lyrics sources wrap too — so this is also what stops lrclib's frequent 503s
  # ("process addon: unexpected status code: 503") failing whole imports. Also:
  # a 60s MusicBrainz timeout, and directories honour the unit's UMask. Drop
  # this once nixpkgs catches up.
  wrtag =
    (pkgs-unstable.wrtag.override { buildGoModule = pkgs-unstable.buildGo127Module; }).overrideAttrs
      (
        finalAttrs: _: {
          version = "0.34.0";
          src = pkgs-unstable.fetchFromGitHub {
            owner = "sentriz";
            repo = "wrtag";
            tag = "v${finalAttrs.version}";
            hash = "sha256-v4F1N5Q3UuD6YwwO1aSpdKgozecgstIXF2leRfFm/2U=";
          };
          vendorHash = "sha256-EchVZbdpXXJ4D+5PxwkdEHVoAQOVzn7qGbSEQmNjrvQ=";
          # wrtag moves the tracks first and runs addons after, so an lrclib 429
          # in the lyrics addon failed a job whose files were already in the
          # library; a retry then found an empty source dir ("no tracks").
          patches = [
            # Backport from 0.35 (unreleased): send an lrclib app id, which
            # raises its rate limit, and pace requests to 180/min to match.
            (pkgs-unstable.fetchpatch {
              url = "https://github.com/sentriz/wrtag/commit/84e3a459f68f135b276efeb28fef2d308dfd9f61.patch";
              hash = "sha256-XMZudKl8kUe84zPPWAmmgzLarjd3AESw/KGeMIwXtUU=";
            })
            # Log a failed lyrics lookup and skip the track instead of
            # failing the whole import.
            ./wrtag-lyrics-nonfatal.patch
          ];
        }
      );

  # Shared with the slskd post-download hook (see slskd.nix). Defines how
  # releases are laid out in the Navidrome library and what extra metadata
  # wrtag writes.
  wrtagEnv = {
    # Path-format syntax is for wrtag v0.30+ (running v0.31.x). v0.30.0 changed
    # the template data model; old v0.2x configs error with e.g.
    # `function "disambiguation" not defined`. What moved from functions to
    # precomputed fields on the template data:
    #   disambiguation .Release   -> .ReleaseDisambiguation
    #   isCompilation .Release.ReleaseGroup -> .IsCompilation
    #   .TrackNum -> .Track.Position;  len .Tracks -> .Media.TrackCount
    #   .Tracks -> .Media;  .Media.Position is the disc number
    # Still functions: artists, artistsString, safepath, pad0, sort, join.
    WRTAG_PATH_FORMAT = "/var/lib/navidrome/music/{{ artists .Release.Artists | sort | join \"; \" | safepath }}/({{ .Release.ReleaseGroup.FirstReleaseDate.Year }}) {{ .Release.Title | safepath }}{{ with .ReleaseDisambiguation }} ({{ . | safepath }}){{ end }}/{{ if gt (len .Release.Media) 1 }}d{{ pad0 2 .Media.Position }} {{ end }}{{ pad0 2 .Track.Position }}.{{ .Media.TrackCount | pad0 2 }} {{ if .IsCompilation }}{{ artistsString .Track.Artists | safepath }} - {{ end }}{{ .Track.Title | safepath }}{{ .Ext }}";
    WRTAG_ADDON = "replaygain true-peak,lyrics lrclib";
    WRTAG_COVER_UPGRADE = "true";
    WRTAG_TAG_CONFIG = "drop COMMENT";
  };
in
{
  sops.secrets."wrtag/env".restartUnits = [ "wrtagweb.service" ];

  # Long-running importer with a job queue and a web UI for resolving
  # low-confidence MusicBrainz matches. slskd POSTs finished download dirs to
  # it; perfect matches import automatically, the rest wait for review.
  systemd.services.wrtagweb = {
    description = "wrtag web importer";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];

    environment = wrtagEnv // {
      WRTAG_WEB_LISTEN_ADDR = "127.0.0.1:7373";
      WRTAG_WEB_DB_PATH = "/var/lib/wrtag/wrtag.db";
      # Drop wrtag's own web-UI login: access to the "/" UI is gated by Authelia
      # forward-auth on the nginx vhost below instead. Note this only disables
      # auth on the UI handler; the external "/op/" API has a separate key check
      # that's always on, so WRTAG_WEB_API_KEY (below) is still required for the
      # slskd post-download hook.
      WRTAG_WEB_AUTH = "disabled";
      # All of wrtag's HTTP goes through http.DefaultTransport, which honours
      # this: MusicBrainz, the Cover Art Archive and its archive.org image
      # redirects, lrclib. Exits through tinyproxy on drake (see
      # ../drake/wrtag-proxy.nix), since MusicBrainz resets many of the
      # handshakes it gets from here, even over a NetBird route via drake.
      HTTPS_PROXY = "http://drake.netbird.cloud:8888";
    };

    path = [ pkgs-unstable.rsgain ]; # wrtag's replaygain addon shells out to it

    serviceConfig = {
      # Reuse the slskd identity: already owns the downloads dir (so `move` can
      # remove the source) and is in the navidrome group (so it can write the
      # music library).
      User = "slskd";
      Group = "slskd";
      SupplementaryGroups = [ "navidrome" ];
      # Provides WRTAG_WEB_API_KEY=... (create this file out of band). Still
      # needed even with WRTAG_WEB_AUTH=disabled: the "/op/" API key check is
      # independent of the UI auth mode and the slskd hook authenticates with it.
      EnvironmentFile = config.sops.secrets."wrtag/env".path;
      StateDirectory = "wrtag";
      # wrtag's go-taglib-wasm backend extracts a wazero runtime into
      # /tmp/go-taglib-wasm; a private /tmp avoids clashing with a copy left
      # there by another user (e.g. a `nix shell` run as root/d3spair), which
      # otherwise causes "permission denied" on that path.
      PrivateTmp = true;
      # Create dirs 2775 and files 0664 so any navidrome-group member can write
      # into a path another one made. The default 0022 yields dirs 2755 (group
      # r-x, no write), so a release dir created by one import blocks the next
      # one that lands inside it. Combined with the setgid on music/ (which
      # forces group navidrome), new paths become navidrome:navidrome 2775.
      UMask = "0002";
      ExecStart = "${wrtag}/bin/wrtagweb";
      # wrtagweb exits 1 ("wait for jobs: context canceled") on a normal
      # SIGTERM, so the nightly restic stop (./restic.nix) and every restart
      # counted as a failure. Treat 1 as success, and restart on any exit so a
      # real crash with status 1 still comes back (a crash loop still hits the
      # start limit and alerts).
      SuccessExitStatus = [ 1 ];
      Restart = "always";
    };
  };

  # Behind Authelia forward-auth (see authelia.nix). Only the public vhost is
  # gated; the slskd post-download hook talks to 127.0.0.1:7373 directly, so
  # automated imports bypass nginx and are unaffected.
  services.nginx.virtualHosts."wrtag.agrshv.dev" = {
    forceSSL = true;
    useACMEHost = "agrshv.dev";

    locations."/internal/authelia/authz" = authelia.authzLocation;

    locations."/" = {
      proxyPass = "http://127.0.0.1:7373";
      extraConfig = authelia.guard;
    };
  };
}
