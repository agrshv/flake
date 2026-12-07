{ lib, pkgs, ... }:
let
  router = "192.168.88.1";

  # Nightly `/export terse` of the MikroTik over SSH, kept for 60 days and
  # backed up by restic (./restic.nix). Most of the router is also in tofu
  # (infra repo, mikrotik/), but not all of it (bridge, interface lists,
  # DHCP server, users…), and an export restores in one paste.
  #
  # The export leaves secrets out (no `show-sensitive`): Wi-Fi and user
  # passwords live in the infra repo's sops file and Bitwarden.
  #
  # Router side, once (WinBox → New Terminal): a user that can only read and
  # log in over SSH, from home-server only, with the key this service
  # generates on its first run (printed in its journal):
  #   /user group add name=backup policy=read,ssh,!write,!policy,!sensitive,!ftp,!reboot,!winbox,!web,!telnet,!local,!password,!sniff,!romon,!test,!api,!rest-api
  #   /user add name=backup group=backup address=192.168.88.23/32 password="<long random, never used>"
  #   /user ssh-keys add user=backup key="<public key from the journal>"
  backup = pkgs.writeShellApplication {
    name = "router-backup";
    runtimeInputs = with pkgs; [
      openssh
      coreutils
      findutils
    ];
    text = ''
      key="$STATE_DIRECTORY/id_ed25519"
      if [ ! -f "$key" ]; then
        ssh-keygen -q -t ed25519 -N "" -C "router-backup@home-server" -f "$key"
        echo "Generated a new key; add it to the router's backup user:"
        cat "$key.pub"
      fi

      mkdir -p "$STATE_DIRECTORY/exports"
      out="$STATE_DIRECTORY/exports/router-$(date +%F).rsc"
      # accept-new pins the router's host key on the first connection.
      ssh -i "$key" -o BatchMode=yes -o ConnectTimeout=20 \
        -o UserKnownHostsFile="$STATE_DIRECTORY/known_hosts" \
        -o StrictHostKeyChecking=accept-new \
        backup@${router} "/export terse" > "$out.tmp"
      # An export that stops early would still look like a file; RouterOS
      # always ends with the last section, so an empty or tiny one means
      # something went wrong.
      [ "$(wc -l < "$out.tmp")" -gt 20 ] || { echo "export too short: $out.tmp" >&2; exit 1; }
      mv "$out.tmp" "$out"

      find "$STATE_DIRECTORY/exports" -name 'router-*.rsc' -mtime +60 -delete
    '';
  };
in
{
  systemd.services.router-backup = {
    description = "Export the MikroTik's configuration";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    serviceConfig = {
      Type = "oneshot";
      DynamicUser = true;
      # /var/lib/router-backup is a symlink into /var/lib/private; restic
      # needs the real path (./restic.nix).
      StateDirectory = "router-backup";
      StateDirectoryMode = "0700";
      ExecStart = lib.getExe backup;
    };
  };

  # Before the Postgres dumps (02:00) and restic, so the night's snapshot has
  # the night's export. Failures alert like every unit (../common/ntfy-alerts.nix).
  systemd.timers.router-backup = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 01:30:00";
      Persistent = true;
    };
  };
}
