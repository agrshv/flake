{ pkgs, ... }:
let
  # config.json is only a bootstrap pointer at the RocksDB — every real
  # setting (accounts, listeners, ACME certs, DKIM keys) lives in the DB
  # itself, so the file can be a read-only store path. The container never
  # writes it.
  #
  # 1.0 can't open a 0.16 store: stalwart-migrate copied /var/lib/stalwart
  # (0.16.27, kept read-only as the rollback source) into this new one.
  dataDir = "/var/lib/stalwart-v1";
  bootstrapConfig = pkgs.writeText "stalwart-config.json" ''
    {
      "@type": "RocksDb",
      "path": "${dataDir}"
    }
  '';
in
{
  # Carried over from the AlmaLinux quadlet: digest-pinned image, host
  # networking, data mounted at the same path as on the host (stalwart-migrate
  # expects that). Bump the pin deliberately — minor releases may migrate the
  # store. Migrating to the native services.stalwart-mail module is a separate
  # step.
  virtualisation.oci-containers = {
    backend = "podman";
    containers.stalwart = {
      image = "docker.io/stalwartlabs/stalwart:v1.1.0-alpine@sha256:8988c12e4070b2d3b96b41478191df21d1a8a06702a249155815b1e497961526";
      volumes = [
        "${dataDir}:${dataDir}"
        "${bootstrapConfig}:/etc/stalwart/config.json"
      ];
      environment = {
        TZ = "Asia/Almaty";
        # Also the passkey relying-party ID (1.1+): sign in at exactly this
        # origin, and changing its host invalidates every registered passkey.
        STALWART_PUBLIC_URL = "https://mail.agrshv.dev";
      };
      extraOptions = [ "--network=host" ];
    };
  };

  # An empty or missing store would boot 1.0 into bootstrap mode — a fresh,
  # accountless server answering on :25. Refuse to start instead.
  systemd.services.podman-stalwart.unitConfig.ConditionPathExists = "${dataDir}/CURRENT";

  # SMTP, submissions (465), IMAPS. HTTPS (JMAP/web-admin) is reached through
  # nginx's SNI router on :443 (./nginx.nix), which forwards to Stalwart's
  # https listener on 127.0.0.1:10443. The OCI security list gates these again
  # upstream (infra repo, oci/network.tf): open or close a port in both.
  #
  # Closed: POP3 (110/995), plain HTTP (8080), and submission with STARTTLS
  # (587) — 465 covers clients, and the security list never let 587 in anyway.
  networking.firewall.allowedTCPPorts = [
    25
    465
    993
  ];

  # ManageSieve, for clients that edit filters directly (Thunderbird's
  # sieve add-on): NetBird peers only, not the internet. Filters are also
  # editable in the web admin and over JMAP on 443.
  networking.firewall.interfaces.wt0.allowedTCPPorts = [ 4190 ];
}
