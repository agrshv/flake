{ config, lib, ... }:
let
  cfg = config.services.factorio;
in
{
  # Public, unlike most of drake: the friends who play aren't on the tailnet,
  # and neither Tailscale Serve nor Funnel carries UDP. udp/34197 is gated a
  # second time by the OCI security list (agrshv/infra oci/network.tf).
  #
  # What keeps strangers out: the game password, a verified factorio.com
  # account (requireUserVerification, the module's default), and not being in
  # the public server list (`public`, off by default).
  services.factorio = {
    enable = true;
    openFirewall = true;
    game-name = "drake";
    # After a crash, continue from the newest autosave, not the last clean stop.
    loadLatestSave = true;
    # Clients must run exactly the server's version, so a nixpkgs bump that
    # moves factorio-headless means everyone updates.
    extraSettingsFile = "/run/credentials/factorio.service/settings.json";
  };

  # The password goes into JSON as is: no double quotes or backslashes in it.
  sops.secrets."factorio/game-password" = { };
  sops.templates."factorio-settings.json" = {
    content = builtins.toJSON {
      game_password = config.sops.placeholder."factorio/game-password";
    };
    restartUnits = [ "factorio.service" ];
  };

  systemd.services.factorio.serviceConfig = {
    # Root-owned; LoadCredential hands it to the DynamicUser. If it is missing
    # the unit fails to start, rather than serving without a password.
    LoadCredential = [
      "settings.json:${config.sops.templates."factorio-settings.json".path}"
    ];
    # A big map must not starve mail or the tailnet's control server.
    CPUWeight = 50;
    MemoryMax = "4G";
  };

  # The module creates a missing world with a random seed and has no option for
  # it, so create it first; its own check then finds the save and does nothing.
  # Only used for a new world: to regenerate, stop the service, move saves/
  # away and start it again.
  systemd.services.factorio.preStart = lib.mkBefore ''
    save=/var/lib/${cfg.stateDirName}/saves/${cfg.saveName}.zip
    test -e "$save" || ${lib.getExe' cfg.package "factorio"} \
      --config=${cfg.configFile} --create="$save" --map-gen-seed=3194498019
  '';

  # DynamicUser, so the real path. Saves are written to a temporary file and
  # renamed, so the server needn't stop for the backup.
  services.restic.backups.drake.paths = [ "/var/lib/private/${cfg.stateDirName}" ];
}
