{ pkgs, ... }:
{
  services.paperless = {
    enable = true;
    # paperless-ngx isn't in cache.nixos.org, so it always builds from source on
    # nixpkgs bumps. The stock derivation runs the full pytest suite at build time
    # (doInstallCheck); skip it so the from-source build is fast.
    package = pkgs.paperless-ngx.overrideAttrs (_: {
      doInstallCheck = false;
    });
    domain = "docs.agrshv.dev";
    database.createLocally = true;
    configureTika = true;
    configureNginx = true;
    exporter.enable = true;
    settings = {
      # eng: passports, visas and receipts carry Latin text (names, MRZ, brands).
      # The module also builds Tesseract with exactly these languages.
      PAPERLESS_OCR_LANGUAGE = "rus+kaz+eng";
      # Phone photos and screenshots often carry no DPI, so Tesseract guesses
      # and OCR comes out as noise. Only applies to images without DPI info.
      # (PAPERLESS_OCR_CLEAN is left off: nixpkgs doesn't ship unpaper on
      # paperless' PATH, and deskew/rotate are already on by default.)
      PAPERLESS_OCR_IMAGE_DPI = 300;
      PAPERLESS_FILENAME_FORMAT = "{{ created_year }}/{{ correspondent }}/{{ created }}_{{ title }}_{{ doc_pk }}";
      PAPERLESS_FILENAME_FORMAT_REMOVE_NONE = true;
    };
  };

  # Tika (from configureTika) is a JVM: it exits 128+SIGTERM on a normal stop,
  # which would count every deploy that restarts it as a failure.
  systemd.services.tika.serviceConfig.SuccessExitStatus = [ 143 ];
}
