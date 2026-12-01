{ authelia, ... }:
{
  # dufs — browser uploads into Kavita's library (./kavita.nix), which has no
  # way to add books itself. Runs as kavita so uploaded files already have the
  # owner Kavita needs; its library watcher picks them up. No accounts or
  # database of its own: Authelia in front is the only gate. (Replaced File
  # Browser, archived upstream on 2026-09-01.)
  services.dufs = {
    enable = true;
    user = "kavita";
    group = "kavita";
    servePath = "/var/lib/kavita/library";
    # 8080 is miniflux. Loopback is the default.
    port = 8085;
    settings = {
      allow-upload = true;
      allow-delete = true;
      allow-search = true;
    };
  };
  # The module sandboxes the unit itself; this is the one bit it leaves out.
  systemd.services.dufs.serviceConfig.ProtectHome = true;

  # Behind Authelia forward-auth: browser-only, so the login redirect is fine
  # (unlike Kavita's OPDS/KOReader clients). Who may reach it is set in
  # ./authelia.nix.
  services.nginx.virtualHosts."files.agrshv.dev" = {
    forceSSL = true;
    useACMEHost = "agrshv.dev";
    # The global 10m default would reject bigger books with a 413.
    extraConfig = ''
      client_max_body_size 500m;
    '';
    locations."/internal/authelia/authz" = authelia.authzLocation;
    locations."/" = {
      proxyPass = "http://127.0.0.1:8085";
      extraConfig = authelia.guard;
    };
  };
}
