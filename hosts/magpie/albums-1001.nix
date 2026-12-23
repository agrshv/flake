{ config, pkgs, ... }:
let
  # Picks Soulseek folders for an album out of slskd's search responses.
  # Inputs: $album and $artist (from 1001 Albums), $n (Deezer track count, 0
  # when unknown), $tried (peers whose download of it already failed, skipped).
  # A folder qualifies when its name (or its parent's) contains the
  # album title (when the title is part of the artist's name, as in
  # Bluesbreakers by John Mayall & The Bluesbreakers, the title has to appear
  # outside one mention of that name, or every folder named after the band
  # would match, compilations included), its audio is all FLAC (lossy or mixed folders are skipped;
  # an album without a FLAC source is left to pick by hand) and it has
  # the expected track count (up to 2x for deluxe editions). Disc subfolders
  # of a multi-disc rip (CD 2, Disc 1, Digital Media 02) are skipped even when
  # one disc happens to have the right count: slskd's hook hands wrtag one
  # folder at a time, and half an album never matches. So are folders holding
  # the same file twice (same size), which throw wrtag's count off. So are
  # live tapes, named after a show date (1996-03-17) or a source (SBD, AUD):
  # a title inside the band's name (Bluesbreakers) matches them too. Emits up to
  # three candidates, best first: exact track count, 16-bit over hi-res, a
  # free upload slot, then the shortest queue and fastest peer.
  pickJq = pkgs.writeText "albums-1001-pick.jq" ''
    def norm: ascii_downcase | gsub("&"; "and") | gsub("[^\\p{L}\\p{N}]"; "");
    def ext: (.filename | ascii_downcase | capture("\\.(?<e>[a-z0-9]+)$").e) // "";
    def dir: .filename | sub("\\\\[^\\\\]*$"; "");
    # drop_once(s): the input with its first occurrence of s removed.
    def drop_once($s): index($s) as $i | if $i == null then . else .[:$i] + .[$i + ($s | length):] end;

    ($album | norm) as $want
    | ($artist | norm) as $by
    | ($by != $want and ($by | contains($want))) as $inside
    | [ .[] as $r
        | select($tried | index($r.username) | not)
        | $r.files
        | map(. + {ext: ext} | select(.ext | IN("flac", "mp3", "m4a", "aac", "ogg", "opus", "wma", "wav", "ape", "wv", "alac")))
        | group_by(dir)
        | .[]
        | (.[0] | dir) as $dir
        | select($dir | split("\\") | .[-2:] | join(" ") | norm | (if $inside then drop_once($by) else . end) | contains($want))
        | select($dir | split("\\") | .[-1] | test("^\\W*(cd|dis[ck]|digital media|vinyl)\\W*\\d+\\W*$"; "i") | not)
        | select((map(.size) | unique | length) == length)
        | select($dir | split("\\") | .[-2:] | join(" ") | test("\\b(19|20)\\d\\d[-.]\\d\\d[-.]\\d\\d\\b|\\b(sbd|aud|bootleg)\\b"; "i") | not)
        | select(all(.[]; .ext == "flac"))
        | length as $count
        | select(if $n > 0 then $count >= $n and $count <= 2 * $n else $count >= 3 end)
        | {
            username: $r.username,
            dir: $dir,
            count: $count,
            format: "FLAC",
            files: map({filename, size}),
            rank: [
              (if $n > 0 and $count == $n then 0 else 1 end),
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
  # download.
  #
  # State lives in $STATE_DIRECTORY. `seen` lists albums that are finished
  # with: in the library, or given up on (no source; a push says to pick one
  # by hand). A queued download is only `pending` (pending.json: when, from
  # whom, which folder) until it shows up in the library. Each run checks it
  # against slskd: a transfer that failed, or one still missing from the
  # library after $grace, is searched again without the peers that already
  # failed, up to $max_tries peers. An album that errors out (slskd down, API
  # unreachable) is not recorded, so the next run retries it and ntfy-alerts
  # reports the failure. Modes:
  #   today     (default, the timer) today's album with its own push to ntfy
  #             "albums", plus every unrated album from the history, pushed
  #             as one summary when anything about them changed
  #   backfill  the same, but always pushes the summary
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
      pending="$STATE_DIRECTORY/pending.json"
      grace=$((12 * 3600))
      max_tries=3
      touch "$seen"
      if [ ! -s "$pending" ]; then
        echo '{}' >"$pending"
      fi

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

      # pending_set <uuid> <entry json, or "" to drop it>
      pending_set() {
        local tmp
        tmp=$(mktemp "$STATE_DIRECTORY/pending.XXXXXX")
        if [ -n "$2" ]; then
          jq --arg u "$1" --argjson e "$2" '.[$u] = $e' "$pending" >"$tmp"
        else
          jq --arg u "$1" 'del(.[$u])' "$pending" >"$tmp"
        fi
        mv "$tmp" "$pending"
      }

      # transfer_state <user> <folder>: active (still transferring), failed
      # (a file was rejected, errored, aborted, ...), downloaded, or gone (no
      # longer in slskd's transfer list).
      transfer_state() {
        local transfers
        transfers=$(curl -fsS -m 30 "$slskd/transfers/downloads/$(jq -rn --arg u "$1" '$u | @uri')") || transfers='{}'
        jq -r --arg dir "$2" '
          [.directories[]? | select(.directory == $dir) | .files[].state] as $s
          | if $s == [] then "gone"
            elif any($s[]; startswith("Completed") | not) then "active"
            elif all($s[]; . == "Completed, Succeeded") then "downloaded"
            else "failed" end' <<<"$transfers"
      }

      # handle <album json> <notify|quiet>. Its last line of output is
      # "result: seen|pending|in-library|queued|no-source|unfiled".
      handle() {
        local album=$1 mode=$2
        local uuid artist name year deezer cover title entry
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

        # notify <push message> <tags> [extra curl args...]
        notify() {
          if [ "$mode" = notify ]; then
            post "$title" "$1" "$2" "$cover" "''${@:3}"
          fi
        }

        # done_ <result> <push message> <tags> [extra curl args...]: finished
        # with this album for good.
        done_() {
          local result=$1
          shift
          notify "$@"
          echo "$uuid" >>"$seen"
          pending_set "$uuid" ""
          echo "result: $result"
        }

        entry=$(jq -c --arg u "$uuid" '.[$u] // empty' "$pending")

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
          if [ -n "$entry" ]; then
            done_ in-library "Downloaded and filed, ready on Navidrome." cd
          else
            done_ in-library "Already in your library, ready on Navidrome." cd
          fi
          return 0
        fi

        # Queued earlier but not in the library yet: wait for it, or search
        # again when the download failed or never arrived.
        local tried='[]'
        if [ -n "$entry" ]; then
          local user dir age state
          user=$(jq -r .user <<<"$entry")
          dir=$(jq -r .dir <<<"$entry")
          age=$(($(date +%s) - $(jq .since <<<"$entry")))
          state=$(transfer_state "$user" "$dir")
          echo "pending: $state, queued from $user $((age / 3600))h ago"
          case "$state" in
          active)
            echo "result: pending"
            return 0
            ;;
          downloaded | gone)
            if [ "$age" -lt "$grace" ]; then
              echo "result: pending"
              return 0
            fi
            if [ "$state" = downloaded ]; then
              done_ unfiled "Downloaded, but wrtag has not filed it into the library; check it there." warning \
                -H "Actions: view, Open wrtag, https://wrtag.agrshv.dev"
              return 0
            fi
            ;;
          esac
          tried=$(jq -c .tried <<<"$entry")
          if [ "$(jq length <<<"$tried")" -ge "$max_tries" ]; then
            echo "$max_tries downloads failed, giving up"
            done_ no-source "$max_tries downloads from Soulseek failed; pick one by hand." warning \
              -H "Actions: view, Open slskd, https://slskd.agrshv.dev/searches"
            return 0
          fi
          echo "searching again, skipping $(jq -r 'join(", ")' <<<"$tried")"
        fi

        # Expected track count from Deezer's public API, 0 when unknown (the
        # picker then accepts any folder of 3+ tracks).
        local tracks=0
        if [ -n "$deezer" ]; then
          tracks=$(curl -fsS -m 20 "https://api.deezer.com/album/$deezer" | jq '.nb_tracks // 0') || tracks=0
        fi

        # Soulseek matches words, so search on plain lowercase words only.
        # search <query>: prints slskd's responses to it.
        search() {
          local id
          id=$(cat /proc/sys/kernel/random/uuid)
          echo "searching slskd for '$1' (expecting $tracks tracks)" >&2
          jq -n --arg id "$id" --arg q "$1" \
            '{id: $id, searchText: $q, searchTimeout: 30000, filterResponses: true, minimumResponseFileCount: 3}' |
            curl -fsS -m 30 -H 'Content-Type: application/json' --data-binary @- "$slskd/searches" >/dev/null || return

          for _ in $(seq 40); do
            sleep 5
            if [ "$(curl -fsS -m 30 "$slskd/searches/$id" | jq .isComplete)" = true ]; then
              break
            fi
          done
          curl -fsS -m 120 "$slskd/searches/$id/responses"
        }

        local query responses
        query=$(jq -rn --arg s "$artist $name" '$s | ascii_downcase | gsub("[^\\p{L}\\p{N}]+"; " ") | gsub("^ +| +$"; "")')
        responses=$(search "$query")
        # The Soulseek server hands clients a list of excluded phrases (rights
        # holders' takedowns, e.g. "merriweather post pavilion") and peers drop
        # any search containing one, so it gets no responses at all. Words
        # with their first letter wildcarded (*erriweather) slip past it.
        if [ "$(jq length <<<"$responses")" -eq 0 ]; then
          query=$(jq -rn --arg q "$query" '$q | split(" ") | map(if length > 1 then "*" + .[1:] else . end) | join(" ")')
          responses=$(search "$query")
        fi

        local candidates pick summary
        candidates=$(
          jq -c --arg album "$name" --arg artist "$artist" --argjson n "$tracks" --argjson tried "$tried" -f ${pickJq} <<<"$responses"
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
            pending_set "$uuid" "$(
              jq -c --argjson now "$(date +%s)" --argjson tried "$tried" \
                '{since: $now, user: .username, dir, tried: ($tried + [.username])}' <<<"$pick"
            )"
            notify "Downloading $summary. wrtag files it into the library when it finishes." arrow_down
            echo "result: queued"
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

      # sweep <today|backfill>: today's album (pushed on its own) and every
      # unrated album from the history (one summary push).
      sweep() {
        local kind=$1 project current albums a uuid mode label out
        project=$(fetch_project)
        current=$(jq -r '.currentAlbum.uuid // ""' <<<"$project")
        mapfile -t albums < <(jq -c '
          [.currentAlbum // empty] + [.history[] | select(.rating == null) | .album]
          | reduce .[] as $a ([]; if any(.[]; .uuid == $a.uuid) then . else . + [$a] end)
          | .[]' <<<"$project")

        local total=0 in_library=0 queued=0 waiting=0 earlier=0 failed=0
        local missing=() unfiled=() failures=()
        for a in "''${albums[@]}"; do
          uuid=$(jq -r .uuid <<<"$a")
          label=$(jq -r '"\(.artist) – \(.name)"' <<<"$a")
          mode=quiet
          if [ "$uuid" = "$current" ]; then
            mode=notify
          else
            total=$((total + 1))
          fi
          # A separate process, so errexit still stops this album on an error
          # (it is ignored inside a function or subshell tested by `if`).
          if out=$("$0" album "$a" "$mode"); then
            printf '%s\n' "$out"
            if [ "$mode" = notify ]; then
              continue
            fi
            case "$(tail -n 1 <<<"$out")" in
            "result: in-library") in_library=$((in_library + 1)) ;;
            "result: queued") queued=$((queued + 1)) ;;
            "result: pending") waiting=$((waiting + 1)) ;;
            "result: no-source") missing+=("$label") ;;
            "result: unfiled") unfiled+=("$label") ;;
            "result: seen") earlier=$((earlier + 1)) ;;
            esac
          else
            printf '%s\n' "$out"
            echo "$label failed" >&2
            failed=$((failed + 1))
            failures+=("$label")
          fi
        done

        local msg changed
        msg="$total unrated from the history: $queued queued, $in_library filed into the library, $waiting still downloading, ''${#missing[@]} with no good source, ''${#unfiled[@]} not filed, $earlier handled before, $failed failed."
        if [ "''${#missing[@]}" -gt 0 ]; then
          msg+=$'\n\nPick by hand:\n'$(printf '• %s\n' "''${missing[@]}")
        fi
        if [ "''${#unfiled[@]}" -gt 0 ]; then
          msg+=$'\n\nDownloaded but not filed (check wrtag):\n'$(printf '• %s\n' "''${unfiled[@]}")
        fi
        if [ "$failed" -gt 0 ]; then
          msg+=$'\n\nFailed (retried on the next run):\n'$(printf '• %s\n' "''${failures[@]}")
        fi
        printf '%s\n' "$msg"
        changed=$((queued + in_library + ''${#missing[@]} + ''${#unfiled[@]}))
        if [ "$kind" = backfill ] || [ "$changed" -gt 0 ]; then
          post "1001 Albums backfill" "$msg" inbox_tray ""
        fi
        # Failures make the unit fail, so ntfy-alerts says so too.
        [ "$failed" -eq 0 ]
      }

      case "''${1:-today}" in
      album)
        handle "$2" "$3"
        ;;
      today | backfill)
        lock
        sweep "''${1:-today}"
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
  # seen list keeps repeat runs to a single API call plus a check of each
  # download still pending.
  systemd.timers.albums-1001 = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "00/3:00";
      Persistent = true;
      RandomizedDelaySec = "5m";
    };
  };
}
