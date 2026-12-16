{
  lib,
  modulesPath,
  pkgs,
  ...
}:
let
  # Everything but the store location (accounts, listeners, ACME certs, DKIM
  # keys, tracers) lives in the RocksDB itself; config.json only points at it.
  #
  # 1.0 can't open a 0.16 store: stalwart-migrate copied /var/lib/stalwart
  # (0.16.27, kept read-only as the rollback source) into this one.
  dataDir = "/var/lib/stalwart-v1";

  # The uid/gid the OCI container ran as, which owns the store. Pinned so the
  # move to the native service needs no chown and going back stays a revert.
  id = 2000;

  # Upstream's release binary, not nixpkgs' stalwart_1. 1.x stamps the store
  # with the edition that created it, and this one came from the Docker
  # image, i.e. the AGPL3/SEL edition; nixpkgs builds the AGPL-only edition,
  # which refuses it ("created by the Stalwart AGPL3/SEL edition and cannot
  # be opened by this edition"). nixpkgs' SEL variant
  # (stalwart_1.override { stalwartEnterprise = true; }) is unfree, so not
  # cached, and drake (2 cores, 11 GB) would compile all of Stalwart itself.
  # Static musl build: nothing to patch. Bump version and both hashes
  # together (binary: the release's .sha256 asset, as SRI).
  stalwart = pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "stalwart-bin";
    version = "1.2.3";
    binary = pkgs.fetchurl {
      url = "https://github.com/stalwartlabs/stalwart/releases/download/v${finalAttrs.version}/stalwart-aarch64-unknown-linux-musl.tar.gz";
      hash = "sha256-Nwq+nLqNg0vNzRTpZApk+VNs+6nkV0VDjbgaRkP7Ogw=";
    };
    # Not built from: provision type-checks its plan against
    # ${package.src}/resources/schema/schema.json.gz, so src is just that
    # file, from the same tag.
    src = pkgs.runCommand "stalwart-schema-${finalAttrs.version}" { } ''
      install -Dm644 ${
        pkgs.fetchurl {
          url = "https://raw.githubusercontent.com/stalwartlabs/stalwart/v${finalAttrs.version}/resources/schema/schema.json.gz";
          hash = "sha256-4wEz7pT1ZPeLGW6a6YwN3fqpYpC0LDaqXVIDzQLoMg4=";
        }
      } $out/resources/schema/schema.json.gz
    '';
    dontUnpack = true;
    installPhase = ''
      runHook preInstall
      tar -xzf $binary stalwart
      install -Dm755 stalwart $out/bin/stalwart
      runHook postInstall
    '';
    dontStrip = true;
    meta = {
      description = "Stalwart mail and collaboration server (upstream AGPL3/SEL binary)";
      homepage = "https://stalw.art";
      license = [
        lib.licenses.agpl3Only
        lib.licenses.stalwart
      ];
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
      platforms = [ "aarch64-linux" ];
      mainProgram = "stalwart";
    };
  });
in
{
  # nixpkgs' module can't run 1.x yet: vendored from NixOS/nixpkgs#552103
  # (see ../../modules/stalwart) until it merges. agrshv/flake#49 tracks it.
  disabledModules = [ "${modulesPath}/services/mail/stalwart.nix" ];
  imports = [
    # Without its meta: meta.doc adds stalwart.md's sections to the NixOS
    # manual, whose build rejects anchors missing from nixpkgs' redirects.json
    # (the PR adds them there; a vendored copy can't).
    (
      let
        vendored = import ../../modules/stalwart;
      in
      lib.setFunctionArgs (args: removeAttrs (vendored args) [ "meta" ]) (lib.functionArgs vendored)
    )
    ../../modules/stalwart/provision.nix
    ./stalwart-provision.nix
  ];

  services.stalwart = {
    enable = true;
    package = stalwart;
    # The module was first enabled here on 26.11; anything from 26.05 on
    # names the user, unit and state directory "stalwart".
    stateVersion = "26.11";
    inherit dataDir;
    settings = {
      "@type" = "RocksDb";
      path = dataDir;
    };
    # Also the passkey relying-party ID (1.1+): sign in at exactly this
    # origin, and changing its host invalidates every registered passkey.
    url = "https://mail.agrshv.dev";
  };

  # The SEL licence is unfree in nixpkgs; allow exactly this package.
  nixpkgs.config.allowUnfreePredicate = pkg: lib.getName pkg == "stalwart-bin";

  users.users.stalwart.uid = id;
  users.groups.stalwart.gid = id;

  systemd.services.stalwart = {
    # As in the container; drake itself runs on UTC.
    environment.TZ = "Asia/Almaty";

    # An empty or missing store would boot 1.x into bootstrap mode: a fresh,
    # accountless server answering on :25. Refuse to start instead.
    unitConfig.ConditionPathExists = [ "${dataDir}/CURRENT" ];

    serviceConfig = {
      # The module's StateDirectory is /var/lib/stalwart, here the frozen 0.16
      # store: systemd would take it over and open it up to 0755. Manage the
      # live store instead, and keep it private.
      StateDirectory = lib.mkForce "stalwart-v1";
      StateDirectoryMode = "0700";
      # Under 1.x the module sets up no tracer, and Stalwart's fallback writes
      # to /var/log/stalwart, which ProtectSystem=strict makes read-only.
      # drake's store has its own tracer already; this is the safety net.
      LogsDirectory = "stalwart";
    };
  };

  # The module would create ${dataDir}/db; this store sits at dataDir itself.
  systemd.tmpfiles.settings."10-stalwart" = lib.mkForce { };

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
  # sieve add-on): tailnet peers only, not the internet. Filters are also
  # editable in the web admin and over JMAP on 443.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 4190 ];
}
