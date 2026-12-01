{ config, pkgs, ... }:
let
  # Picks Soulseek folders for an album out of slskd's search responses.
  # Inputs: $album (title from 1001 Albums), $n (Deezer track count, 0 when
  # unknown). A folder qualifies when its name (or its parent's) contains the
  # album title, it is a single format (FLAC, or MP3 at 256k+/VBR) and it has
  # the expected track count (up to 2x for deluxe editions). Multi-disc rips
  # split into CD1/CD2 subfolders fall short of the count and are skipped on
  # purpose: slskd's hook would hand wrtag one disc at a time. Emits up to
  # three candidates, best first: exact track count, FLAC over MP3, 16-bit
  # over hi-res, a free upload slot, then the shortest queue and fastest peer.
  pickJq = pkgs.writeText "albums-1001-pick.jq" ''
    def norm: ascii_downcase | gsub("[^\\p{L}\\p{N}]"; "");
    def ext: (.filename | ascii_downcase | capture("\\.(?<e>[a-z0-9]+)$").e) // "";
    def dir: .filename | sub("\\\\[^\\\\]*$"; "");

    ($album | norm) as $want
    | [ .[] as $r
        | $r.files
        | map(. + {ext: ext} | select(.ext == "flac" or .ext == "mp3"))
        | group_by(dir)
        | .[]
        | (.[0] | dir) as $dir
        | select($dir | split("\\") | .[-2:] | join(" ") | norm | contains($want))
        | select(map(.ext) | unique | length == 1)
        | (.[0].ext == "flac") as $flac
        | select($flac or all(.[]; .isVariableBitRate == true or (.bitRate // 0) >= 256))
        | length as $count
        | select(if $n > 0 then $count >= $n and $count <= 2 * $n else $count >= 3 end)
        | {
            username: $r.username,
            dir: $dir,
            count: $count,
            format: (if $flac then "FLAC" else "MP3" end),
            files: map({filename, size}),
            rank: [
              (if $n > 0 and $count == $n then 0 else 1 end),
              (if $flac then 0 else 1 end),
              (if any(.[]; (.bitDepth // 16) > 16) then 1 else 0 end),
              (if $r.hasFreeUploadSlot then 0 else 1 end),
              $r.queueLength,
              -$r.uploadSpeed
            ]
          }
      ]
    | sort_by(.rank) | .[:3] | .[] | del(.rank)
  '';

  # Gets 1001 Albums picks into the Navidrome library: an album that is not
  # there yet is searched on Soulseek and the best folder queued in slskd.
  # slskd's DownloadDirectoryComplete hook then hands it to wrtag (see
  # slskd.nix / wrtag.nix), so it lands in the library like any manual
  # download. Each album is handled once (state in $STATE_DIRECTORY/seen); one
  # that errors out is not recorded, so the next run retries it and ntfy-alerts
  # reports the failure. Modes:
  #   today     (default, the timer) today's album, with a push to ntfy "albums"
  #   backfill  every album in the history not rated yet, one summary push
  #   album <json> <notify|quiet>   one album; used by the other two
  albums-1001 = pkgs.writeShellApplication {
    name = "albums-1001";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.findutils
      pkgs.gnugrep
      pkgs.jq
      pkgs.util-linux # flock
    ];
    text = ''
      : "''${ALBUMS_PROJECT:?ALBUMS_PROJECT is not set}"
      : "''${NTFY_TOKEN:?NTFY_TOKEN is not set}"

      music=/var/lib/navidrome/music
      slskd=http://127.0.0.1:5030/api/v0
      ntfy=https://ntfy.agrshv.dev:2443/albums
      page="https://1001albumsgenerator.com/$ALBUMS_PROJECT"
      seen="$STATE_DIRECTORY/seen"
      touch "$seen"

      # post <title> <message> <tags> <cover url or ""> [extra curl args...]
      post() {
        local title=$1 msg=$2 tags=$3 cover=$4
        shift 4
        local args=(-H "Authorization: Bearer $NTFY_TOKEN" -H "Title: $title" -H "Tags: $tags" -H "Click: $page")
        if [ -n "$cover" ]; then
          args+=(-H "Attach: $cover")
        fi
        curl -fsS -m 15 --retry 3 "''${args[@]}" "$@" -d "$msg" "$ntfy" >/dev/null
      }

      # handle <album json> <notify|quiet>. Its last line of output is
      # "result: seen|in-library|queued|no-source".
      handle() {
        local album=$1 mode=$2
        local uuid artist name year deezer cover title
        uuid=$(jq -r .uuid <<<"$album")
        if grep -qxF "$uuid" "$seen"; then
          echo "result: seen"
          return 0
        fi

        artist=$(jq -r .artist <<<"$album")
        name=$(jq -r .name <<<"$album")
        year=$(jq -r '.releaseDate // ""' <<<"$album")
        deezer=$(jq -r '.deezerId // ""' <<<"$album")
        cover=$(jq -r '.images[0].url // ""' <<<"$album")
        title="$artist – $name''${year:+ ($year)}"
        echo "album: $title"

        # done_ <result> <push message> <tags> [extra curl args...]
        done_() {
          local result=$1
          shift
          if [ "$mode" = notify ]; then
            post "$title" "$1" "$2" "$cover" "''${@:3}"
          fi
          echo "$uuid" >>"$seen"
          echo "result: $result"
        }

        # Library layout is <Artist>/(<Year>) <Title>[ (<disambiguation>)]
        # (WRTAG_PATH_FORMAT). Compare loosely: case, punctuation and a leading
        # "The" ignored, artist dir containing the artist (joint releases),
        # album dir starting with the title (editions, disambiguations).
        local in_library
        in_library=$(
          find "$music" -mindepth 2 -maxdepth 2 -type d -printf '%P\n' |
            jq -Rn --arg artist "$artist" --arg album "$name" '
              def norm: ascii_downcase | sub("^the "; "") | gsub("[^\\p{L}\\p{N}]"; "");
              ($artist | norm) as $a | ($album | norm) as $b
              | any(inputs | split("/");
                  (.[0] | norm | contains($a))
                  and (.[1] | sub("^\\(\\d{4}\\) "; "") | norm | startswith($b)))'
        )
        if [ "$in_library" = true ]; then
          done_ in-library "Already in your library, ready on Navidrome." cd
          return 0
        fi

        # Expected track count from Deezer's public API, 0 when unknown (the
        # picker then accepts any folder of 3+ tracks).
        local tracks=0
        if [ -n "$deezer" ]; then
          tracks=$(curl -fsS -m 20 "https://api.deezer.com/album/$deezer" | jq '.nb_tracks // 0') || tracks=0
        fi

        # Soulseek matches words, so search on plain lowercase words only.
        local query id
        query=$(jq -rn --arg s "$artist $name" '$s | ascii_downcase | gsub("[^\\p{L}\\p{N}]+"; " ") | gsub("^ +| +$"; "")')
        id=$(cat /proc/sys/kernel/random/uuid)
        echo "searching slskd for '$query' (expecting $tracks tracks)"
        jq -n --arg id "$id" --arg q "$query" \
          '{id: $id, searchText: $q, searchTimeout: 30000, filterResponses: true, minimumResponseFileCount: 3}' |
          curl -fsS -m 30 -H 'Content-Type: application/json' --data-binary @- "$slskd/searches" >/dev/null

        for _ in $(seq 40); do
          sleep 5
          if [ "$(curl -fsS -m 30 "$slskd/searches/$id" | jq .isComplete)" = true ]; then
            break
          fi
        done

        local candidates pick user summary
        candidates=$(
          curl -fsS -m 120 "$slskd/searches/$id/responses" |
            jq -c --arg album "$name" --argjson n "$tracks" -f ${pickJq}
        )

        # Peers go offline or refuse; fall through to the next candidate.
        while IFS= read -r pick; do
          [ -n "$pick" ] || continue
          user=$(jq -r .username <<<"$pick")
          if jq -c .files <<<"$pick" |
            curl -fsS -m 60 -H 'Content-Type: application/json' --data-binary @- \
              "$slskd/transfers/downloads/$(jq -rn --arg u "$user" '$u | @uri')" >/dev/null; then
            summary=$(jq -r '"\(.count) \(.format) tracks from \(.username)"' <<<"$pick")
            echo "queued: $summary ($(jq -r .dir <<<"$pick"))"
            done_ queued "Downloading $summary. wrtag files it into the library when it finishes." arrow_down
            return 0
          fi
          echo "enqueue from $user failed, trying the next candidate" >&2
        done <<<"$candidates"

        echo "no usable source found"
        done_ no-source "No good source on Soulseek; pick one by hand." warning \
          -H "Actions: view, Open slskd, https://slskd.agrshv.dev/searches"
      }

      fetch_project() {
        curl -fsS -m 30 --retry 3 "https://1001albumsgenerator.com/api/v1/projects/$ALBUMS_PROJECT"
      }

      # One run at a time, so the timer and a backfill never race on an album.
      lock() {
        exec 9>"$STATE_DIRECTORY/lock"
        flock 9
      }

      case "''${1:-today}" in
      album)
        handle "$2" "$3"
        ;;

      today)
        lock
        project=$(fetch_project)
        album=$(jq -c '.currentAlbum // empty' <<<"$project")
        if [ -z "$album" ]; then
          echo "no current album"
          exit 0
        fi
        handle "$album" notify
        ;;

      backfill)
        lock
        project=$(fetch_project)
        mapfile -t albums < <(jq -c '.history[] | select(.rating == null) | .album' <<<"$project")
        echo "backfill: ''${#albums[@]} unrated albums"

        in_library=0 queued=0 earlier=0 failed=0
        missing=() failures=()
        for a in "''${albums[@]}"; do
          label=$(jq -r '"\(.artist) – \(.name)"' <<<"$a")
          # A separate process, so errexit still stops this album on an error
          # (it is ignored inside a function or subshell tested by `if`).
          if out=$("$0" album "$a" quiet); then
            printf '%s\n' "$out"
            case "$(tail -n 1 <<<"$out")" in
            "result: in-library") in_library=$((in_library + 1)) ;;
            "result: queued") queued=$((queued + 1)) ;;
            "result: no-source") missing+=("$label") ;;
            "result: seen") earlier=$((earlier + 1)) ;;
            esac
          else
            printf '%s\n' "$out"
            echo "backfill: $label failed" >&2
            failed=$((failed + 1))
            failures+=("$label")
          fi
        done

        msg="''${#albums[@]} unrated: $queued queued, $in_library already in the library, ''${#missing[@]} with no good source, $earlier handled before, $failed failed."
        if [ "''${#missing[@]}" -gt 0 ]; then
          msg+=$'\n\nPick by hand:\n'$(printf '• %s\n' "''${missing[@]}")
        fi
        if [ "$failed" -gt 0 ]; then
          msg+=$'\n\nFailed (retried on the next backfill):\n'$(printf '• %s\n' "''${failures[@]}")
        fi
        printf '%s\n' "$msg"
        post "1001 Albums backfill" "$msg" inbox_tray ""
        # Failures make the unit fail, so ntfy-alerts says so too.
        [ "$failed" -eq 0 ]
        ;;

      *)
        echo "usage: albums-1001 [today|backfill]" >&2
        exit 2
        ;;
      esac
    '';
  };

  serviceConfig = {
    Type = "oneshot";
    # NTFY_TOKEN from the alerts env, the project name from its own secret.
    EnvironmentFile = [
      config.sops.secrets."ntfy/env".path
      config.sops.secrets."albums-1001/env".path
    ];
    # Read access to the library only, through the navidrome group.
    User = "slskd";
    Group = "slskd";
    SupplementaryGroups = [ "navidrome" ];
    StateDirectory = "albums-1001";
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateTmp = true;
    NoNewPrivileges = true;
  };

  unitDeps = {
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
      "slskd.service"
    ];
  };
in
{
  # ALBUMS_PROJECT=<1001albumsgenerator.com project name>
  sops.secrets."albums-1001/env" = { };

  systemd.services.albums-1001 = unitDeps // {
    description = "Fetch today's 1001 Albums pick into the music library";
    serviceConfig = serviceConfig // {
      ExecStart = "${albums-1001}/bin/albums-1001 today";
    };
  };

  # Started by hand: `systemctl start --no-block albums-1001-backfill`. Each
  # album takes up to a few minutes of searching, so a long history runs for a
  # while; follow it with `journalctl -fu albums-1001-backfill`.
  systemd.services.albums-1001-backfill = unitDeps // {
    description = "Fetch every unrated 1001 Albums pick into the music library";
    serviceConfig = serviceConfig // {
      ExecStart = "${albums-1001}/bin/albums-1001 backfill";
    };
  };

  # Every 3 hours: the new album appears at a time set per project, and the
  # seen list keeps repeat runs to a single API call.
  systemd.timers.albums-1001 = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "00/3:00";
      Persistent = true;
      RandomizedDelaySec = "5m";
    };
  };
}
