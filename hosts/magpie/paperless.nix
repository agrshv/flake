{ config, pkgs, ... }:
let
  cfg = config.services.paperless;

  # Lists documents whose "Срок действия" custom field is 60/30/14/7/1/0 days
  # away, one JSON object per line. Runs inside paperless' Django shell, so it
  # needs no API token. Documents tagged "неактуально" (superseded permits and
  # the like) are skipped.
  expiringQuery = pkgs.writeText "paperless-expiring.py" ''
    import json
    from datetime import date

    from documents.models import CustomFieldInstance

    MILESTONES = {60, 30, 14, 7, 1, 0}
    today = date.today()
    fields = (
        CustomFieldInstance.objects.filter(
            field__name="Срок действия",
            value_date__isnull=False,
            document__deleted_at__isnull=True,
        )
        .exclude(document__tags__name="неактуально")
        .select_related("document")
    )
    for f in fields:
        left = (f.value_date - today).days
        if left in MILESTONES:
            print(json.dumps({
                "id": f.document.id,
                "title": f.document.title,
                "date": f.value_date.strftime("%d.%m.%Y"),
                "left": left,
            }, ensure_ascii=False))
  '';
in
{
  # PAPERLESS_SOCIALACCOUNT_PROVIDERS='{"openid_connect": {...}}': the Authelia
  # OIDC client (./authelia.nix) with its plaintext secret. The manage wrapper
  # sources this after switching to the paperless user, so paperless owns it.
  sops.secrets."paperless/env" = {
    owner = cfg.user;
    restartUnits = [
      "paperless-web.service"
      "paperless-scheduler.service"
      "paperless-task-queue.service"
      "paperless-consumer.service"
    ];
  };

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
    environmentFile = config.sops.secrets."paperless/env".path;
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

      # Log in through Authelia (OIDC, two-factor). The provider itself, with
      # its secret, comes from `paperless/env`. Existing users link it under
      # Profile → Connected accounts; the password login stays for the mobile
      # app and as a way back in if Authelia is down.
      PAPERLESS_APPS = "allauth.socialaccount.providers.openid_connect";
      PAPERLESS_REDIRECT_LOGIN_TO_SSO = true;
    };
  };

  # Tika (from configureTika) is a JVM: it exits 128+SIGTERM on a normal stop,
  # which would count every deploy that restarts it as a failure.
  systemd.services.tika.serviceConfig.SuccessExitStatus = [ 143 ];

  # Daily push to ntfy "documents" for permits, insurance and passports nearing
  # their "Срок действия". Root, because paperless-manage switches to the
  # paperless user itself; NTFY_TOKEN comes from the alerts env (./default.nix).
  systemd.services.paperless-expiry-reminders = {
    description = "Paperless: remind about expiring documents";
    after = [
      "paperless-web.service"
      "postgresql.service"
    ];
    path = [
      cfg.manage
      pkgs.curl
      pkgs.gnugrep
      pkgs.jq
    ];
    serviceConfig = {
      Type = "oneshot";
      EnvironmentFile = config.sops.secrets."ntfy/env".path;
    };
    script = ''
      : "''${NTFY_TOKEN:?NTFY_TOKEN is not set}"
      paperless-manage shell -c "$(cat ${expiringQuery})" | { grep '^{' || true; } |
        while IFS= read -r doc; do
          jq -c '{
            topic: "documents",
            title: (if .left == 0 then "Сегодня истекает срок действия"
                    else "Через \(.left) дн. истекает срок действия" end),
            message: "\(.title) — до \(.date)",
            priority: (if .left <= 7 then 4 else 3 end),
            tags: ["page_facing_up"],
            click: "https://${cfg.domain}/documents/\(.id)/details"
          }' <<<"$doc" |
            curl -fsS -m 15 --retry 3 -H "Authorization: Bearer $NTFY_TOKEN" \
              --data-binary @- https://ntfy.agrshv.dev:2443/ >/dev/null
        done
    '';
  };
  systemd.timers.paperless-expiry-reminders = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 10:00:00";
      Persistent = true;
    };
  };
}
