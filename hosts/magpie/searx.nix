{ config, ... }:
{
  sops.secrets."searx/env".restartUnits = [ "searx.service" ];

  # SearXNG, the default search engine in Firefox (programs/firefox.nix). The
  # module sets use_default_settings, so everything below is layered on
  # upstream's settings.yml: an `engines` entry with an existing name only
  # changes that engine, the other ~120 keep their defaults.
  services.searx = {
    enable = true;
    environmentFile = config.sops.secrets."searx/env".path;
    settings = {
      server = {
        bind_address = "127.0.0.1";
        port = 8888;
        base_url = "https://search.agrshv.dev";
        secret_key = "$SEARX_SECRET_KEY";
        # Thumbnails and image results load through searx, so the sites they
        # come from don't see the browser's IP or referer.
        image_proxy = true;
        # GET keeps searches in browser history and makes result pages
        # bookmarkable; nothing secret goes in a query string here.
        method = "GET";
      };

      search = {
        autocomplete = "duckduckgo";
        # Each query in the language it is typed in (mostly en/ru).
        default_lang = "auto";
      };

      ui = {
        infinite_scroll = true;
        center_alignment = true;
        # Keep queries out of the tab title (and so out of window lists and
        # screen shares).
        query_in_title = false;
      };

      outgoing = {
        # 3s (upstream) drops Google/Startpage answers on slow days here.
        request_timeout = 5.0;
        max_request_timeout = 10.0;
      };

      engines = [
        # Off upstream; the best general results, and Yandex for Russian.
        {
          name = "google";
          disabled = false;
        }
        {
          name = "yandex";
          disabled = false;
        }
        {
          name = "nixos wiki";
          disabled = false;
        }
        # Brave cloaks result URLs against scraping since 2026-11, so every
        # link comes out as http:///go/v1/... (searxng#6967; upstream disables
        # it too). Only disabled: brave news/images/videos share its network,
        # which `inactive` would break.
        {
          name = "brave";
          disabled = true;
        }
        # Onion search engines: need Tor, which this host doesn't run, so they
        # only log "can't register engine" on every start.
        {
          name = "ahmia";
          inactive = true;
        }
        {
          name = "torch";
          inactive = true;
        }
        # Fails its init here ("engine init was not successful").
        {
          name = "radio browser";
          inactive = true;
        }
      ];
    };
  };
}
