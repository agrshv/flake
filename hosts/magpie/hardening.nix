{ lib, ... }:
let
  # The sandbox nixpkgs gives radarr/sonarr (a .NET app, like kavita and
  # prowlarr), plus a read-only filesystem. Every key is a default, so whatever
  # a module or one of our files sets on the unit wins. Deliberately left out:
  # - MemoryDenyWriteExecute: .NET and the JVM JIT, and wrtag's wazero runtime
  #   generates code at run time.
  # - PrivateUsers: maps every group but the unit's own to nobody, which would
  #   cut wrtagweb off from the navidrome-group music library.
  # - ProcSubset=pid: .NET and the JVM size their heaps from /proc/meminfo.
  baseline = lib.mapAttrs (_: lib.mkDefault) {
    CapabilityBoundingSet = "";
    NoNewPrivileges = true;
    LockPersonality = true;
    PrivateDevices = true;
    PrivateTmp = true;
    ProtectClock = true;
    ProtectControlGroups = true;
    ProtectHome = true;
    ProtectHostname = true;
    ProtectKernelLogs = true;
    ProtectKernelModules = true;
    ProtectKernelTunables = true;
    ProtectProc = "invisible";
    ProtectSystem = "strict";
    RemoveIPC = true;
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_INET"
      "AF_INET6"
    ];
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    SystemCallArchitectures = "native";
    SystemCallFilter = [
      "@system-service"
      "~@privileged"
      "~@debug"
      "~@mount"
      "@chown"
    ];
  };

  # Units whose module or our own file sandboxes them little or not at all
  # (`systemd-analyze security` 8+ on 26.11), with what each still has to write
  # on top of its StateDirectory/CacheDirectory and private /tmp.
  units = {
    kavita = [ "/var/lib/kavita" ]; # config, database and the library
    prowlarr = [ ];
    tika = [ ];
    # Moves finished downloads out of slskd's dir into the music library.
    wrtagweb = [
      "/var/lib/slskd"
      "/var/lib/navidrome/music"
    ];
    paperless-exporter = [ "/var/lib/paperless" ];
  };
in
{
  systemd.services = lib.mapAttrs (_: paths: {
    serviceConfig =
      baseline
      // lib.optionalAttrs (paths != null && paths != [ ]) {
        ReadWritePaths = paths;
      };
  }) units;
}
