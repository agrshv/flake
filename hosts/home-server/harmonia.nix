{ config, ... }:
{
  # Binary cache over this host's /nix/store, at https://cache.agrshv.dev.
  # CI (.forgejo/workflows/check.yml) builds the x86_64 hosts on this box's
  # store, so the laptop's whole closure is here: downloads come from home
  # instead of cache.nixos.org, and overridden packages and private inputs
  # aren't built locally.
  # harmonia signs on the fly with the key below; its public half is in the
  # laptop's trusted keys (../common/desktop.nix).
  #
  # Signing key (public half printed last, goes in desktop.nix). Bump the -N
  # suffix on every new key, so old and new can't be confused anywhere:
  #   sk=$(nix key generate-secret --key-name cache.agrshv.dev-2)
  #   printf 'harmonia:\n    sign-key: %s\n' "$sk" \
  #     | sops --filename-override secrets/harmonia.yaml -e \
  #         --input-type yaml --output-type yaml /dev/stdin > secrets/harmonia.yaml
  #   printf '%s' "$sk" | nix key convert-secret-to-public; unset sk
  # -1 was encrypted to the pre-post-quantum keys, which home-server no longer
  # has, so it couldn't be decrypted and was replaced by -2.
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
      # Ahead of cache.nixos.org (40; lower wins): Fastly routes badly from
      # the office ISP, and this box holds the laptop's whole closure (CI
      # builds it), so the laptop gets everything from here and only goes
      # upstream for paths this store lacks. Clients read this from
      # /nix-cache-info; the module default is 50.
      priority = 30;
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
