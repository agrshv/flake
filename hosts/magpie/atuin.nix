let
  port = 8889; # the default 8888 is SearXNG's (./searx.nix)
in
{
  # Atuin sync server: shell history, end-to-end encrypted by the clients
  # (../../programs/atuin.nix), so the server only ever holds ciphertext. The
  # history lives in the shared Postgres (database and role created by the
  # module), so the nightly pg_dumpall in ./restic.nix backs it up.
  #
  # Registration is closed. To add an account, open it for a moment without
  # a rebuild:
  #   sudo systemctl edit --runtime atuin   # [Service] Environment=ATUIN_OPEN_REGISTRATION=true
  #   sudo systemctl restart atuin
  #   atuin register -u <user> -e <email>   # on the client
  #   sudo systemctl revert atuin && sudo systemctl restart atuin
  services.atuin = {
    enable = true;
    host = "127.0.0.1";
    inherit port;
    openRegistration = false;
  };

  # The CLI can't do Authelia's redirect, so no forward-auth here: Atuin's
  # own accounts guard it, and the vhost is LAN and tailnet only
  # (internalHosts in ./nginx.nix).
  services.nginx.virtualHosts."atuin.agrshv.dev" = {
    forceSSL = true;
    useACMEHost = "agrshv.dev";
    locations."/".proxyPass = "http://127.0.0.1:${toString port}";
  };
}
