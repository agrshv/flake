{ lib, authelia, ... }:
let
  # Quartz 5 sites of the markdown wikis, one per repo on git.agrshv.dev.
  # Name = the repo, the subdomain and the directory under ${root}.
  sites = [
    "notes"
    "deutschland"
  ];
  root = "/var/lib/quartz";
in
{
  # The sites aren't built here: each wiki's own workflow
  # (.forgejo/workflows/quartz.yml in the repo) builds it with Quartz on the
  # `nix` host runner (./forgejo-runner.nix) and publishes it into
  # ${root}/<site>:
  #
  #   releases/<commit>/   one build per push, written by the runner
  #   current -> releases/<commit>   swapped atomically after a build, which
  #                                  then deletes the older releases
  #
  # so a push to the wiki is live in a minute, with no flake change or switch.
  #
  # Runner and nginx share the `quartz` group: the runner (a DynamicUser,
  # whose uid isn't fixed) writes with umask 002 so any later run can
  # delete what an earlier one wrote, and nginx only reads. setgid keeps
  # everything below in the group.
  users.groups.quartz = { };
  users.users.nginx.extraGroups = [ "quartz" ];

  systemd.tmpfiles.settings."10-quartz" =
    lib.genAttrs (map (s: "${root}/${s}") sites ++ [ root ])
      (_: {
        d = {
          user = "root";
          group = "quartz";
          mode = "2770";
        };
      });

  systemd.services.forgejo-runner-home.serviceConfig = {
    SupplementaryGroups = [ "quartz" ];
    # DynamicUser implies ProtectSystem=strict.
    ReadWritePaths = [ root ];
  };

  # The wikis hold the threat model and the job search: private, so behind
  # Authelia for a named user only (rule in ./authelia.nix), like files.
  services.nginx.virtualHosts = lib.genAttrs (map (s: "${s}.agrshv.dev") sites) (
    host:
    let
      site = lib.removeSuffix ".agrshv.dev" host;
    in
    {
      forceSSL = true;
      useACMEHost = "agrshv.dev";
      root = "${root}/${site}/current";
      locations."/internal/authelia/authz" = authelia.authzLocation;
      locations."/" = {
        # Quartz writes wiki/foo.md as wiki/foo.html and links to wiki/foo.
        tryFiles = "$uri $uri.html $uri/ =404";
        extraConfig = authelia.guard + ''
          error_page 404 /404.html;
        '';
      };
    }
  );
}
