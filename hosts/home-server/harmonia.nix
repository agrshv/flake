{ config, ... }:
{
  # Binary cache over this host's /nix/store, at https://cache.agrshv.dev.
  # CI (.forgejo/workflows/check.yml) builds the x86_64 hosts on this box's
  # store, so whatever cache.nixos.org doesn't have (overridden packages,
  # private inputs) is here for the laptop to download instead of build.
  # harmonia signs on the fly with the key below; its public half is in the
  # laptop's trusted keys (../common/desktop.nix).
  #
  # Signing key, created once (public half printed last, goes in desktop.nix):
  #   nix key generate-secret --key-name cache.agrshv.dev-1 > sk
  #   printf 'harmonia:\n    sign-key: %s\n' "$(cat sk)" \
  #     | sops --filename-override secrets/harmonia.yaml -e \
  #         --input-type yaml --output-type yaml /dev/stdin > secrets/harmonia.yaml
  #   nix key convert-secret-to-public < sk; shred -u sk
  sops.secrets."harmonia/sign-key" = {
    sopsFile = ../../secrets/harmonia.yaml;
    restartUnits = [ "harmonia.service" ];
  };

  services.harmonia.cache = {
    enable = true;
    signKeyPaths = [ config.sops.secrets."harmonia/sign-key".path ];
    settings = {
      # Loopback only; nginx terminates TLS. Kavita has :5000.
      bind = "127.0.0.1:5005";
      # 50 is the module default, spelled out because it matters: below
      # cache.nixos.org (40), so clients take nixpkgs from upstream and only
      # come here for paths upstream doesn't have.
      priority = 50;
    };
  };

  # LAN and NetBird only (internalHosts in ./nginx.nix). *.agrshv.dev resolves
  # to this host's NetBird address, so it works wherever NetBird is up.
  services.nginx.virtualHosts."cache.agrshv.dev" = {
    forceSSL = true;
    useACMEHost = "agrshv.dev";
    locations."/" = {
      proxyPass = "http://127.0.0.1:5005";
      # NARs are streamed straight from the store, often hundreds of MB;
      # pass them through rather than spooling them to nginx's temp files.
      extraConfig = ''
        proxy_buffering off;
      '';
    };
  };
}
