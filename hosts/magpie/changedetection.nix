{ authelia, ... }:
let
  port = 5050; # the default 5000 is Kavita's (./kavita.nix)
in
{
  # changedetection.io: watches web pages (prices, restocks, release notes)
  # and notifies on change. Notifications go to drake's ntfy, set up once in
  # the UI (Settings → Notifications) as an Apprise URL:
  #   ntfys://<token>@ntfy.agrshv.dev:2443/changes
  # with the `home-server` publisher's token from ntfy/env (./default.nix),
  # which may write to `changes` (../drake/ntfy.nix).
  #
  # Plain HTTP fetches only. JavaScript-rendered pages would need a headless
  # Chrome next to it (webDriverSupport / playwrightSupport, both containers);
  # add that only once a page actually needs it.
  services.changedetection-io = {
    enable = true;
    listenAddress = "127.0.0.1";
    inherit port;
    baseURL = "https://changes.agrshv.dev";
    behindProxy = true;
  };

  # No login of its own (an optional shared password at most): LAN and
  # tailnet only (internalHosts in ./nginx.nix) and behind Authelia two-factor
  # for its owner only (rule in ./authelia.nix).
  services.nginx.virtualHosts."changes.agrshv.dev" = {
    forceSSL = true;
    useACMEHost = "agrshv.dev";
    locations."/internal/authelia/authz" = authelia.authzLocation;
    locations."/" = {
      proxyPass = "http://127.0.0.1:${toString port}";
      proxyWebsockets = true; # live updates in the watch list
      extraConfig = authelia.guard;
    };
  };
}
