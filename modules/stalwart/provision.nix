{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.stalwart.provision;
  stalwart = config.services.stalwart;
in
{
  options.services.stalwart.provision = {
    enable = lib.mkEnableOption "Stalwart Configuration Provisioning";
    enterprise = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Allow enterprise-only settings";
    };
    package = lib.mkPackageOption pkgs "stalwart-cli" { };
    reloadSettings = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Tell Stalwart to reload its settings when complete";
    };
    urls = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "The URLs of the Stalwart instance to provision onto. If multiple URLs are specified, they will be cycled through until one succeeds.";
    };
    timeout = lib.mkOption {
      type = lib.types.nullOr lib.types.numbers.positive;
      default = null;
      example = 300;
      description = "Timeout after this many seconds.";
    };
    # local: authenticate with an API key instead of the fallback admin.
    apiKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        File holding a Stalwart API key to provision with, instead of the
        fallback administrator. Loaded as a systemd credential, so it can be
        root-only.
      '';
    };

    singletons = lib.mkOption {
      type = lib.types.lazyAttrsOf lib.types.json;
      description = "Singletons to configure.";
      example = {
        SystemSettings = {
          defaultHostname = "mail.example.com";
          defaultDomainId = "#mainDomain";
        };
      };
    };
    objects = lib.mkOption {
      type = lib.types.lazyAttrsOf (
        lib.types.submodule {
          options = {
            reconcile = lib.mkOption {
              type = lib.types.bool;
              description = ''
                Whether to use the `reconcile` operation instead of `upsert`, deleting objects in this set that are not explicitly defined.
                Read the [documentation](https://stalw.art/docs/management/cli/idempotent-plans/#reconciling-to-exact-state) for more information.
              '';
              default = false;
            };

            match = lib.mkOption {
              type = lib.types.nullOr (lib.types.either (lib.types.listOf lib.types.str) lib.types.str);
              apply = v: if lib.isList v then lib.uniqueStrings v else v;
              description = ''
                The fields to match on, a wildcard (`"*"`), or null.
                Read the [documentation](https://stalw.art/docs/management/cli/idempotent-plans/#idempotent-re-runs) for more information.
              '';
              example = [ "name" ];
              default = null;
            };

            scope = lib.mkOption {
              type = lib.types.nullOr lib.types.json;
              description = ''
                Optional scope to restrict which objects this operation can affect.
                Should be a partial value of the object type.
                This is especially useful when `reconcile` is `true`, only objects that match the scope will be considered for deletion.
                Read the [documentation](https://stalw.art/docs/management/cli/idempotent-plans/#scoping-an-operation-with-scope) for more information.
              '';
            };

            objects = lib.mkOption {
              type = lib.types.lazyAttrsOf lib.types.json;
              description = "The objects in the set. Attribute names define IDs that can be referenced with `#name` elsewhere where an ID is expected.";
            };
          };
        }
      );
      description = "Objects to configure.";
      example = {
        NetworkListener = {
          reconcile = false;
          match = [ "name" ];
          objects = {
            nl-mgmt = {
              name = "management";
              protocol = "http";
              bind = [ "[::]:8080" ];
            };
            nl-inc = {
              name = "incoming";
              protocol = "submissions";
              bind = [ "[::]:465" ];
              implicitTls = true;
            };
          };
        };
        Domain = {
          reconcile = true;
          match = [ "name" ];
          objects = {
            mainDomain = {
              name = "mail.example.com";
              certificateManagement."@type" = "Manual";
              dkimManagement."@type" = "Manual";
              dnsManagement."@type" = "Manual";
              subAddressing."@type" = "Enabled";
            };
          };
        };
      };
    };

    result = lib.mkOption {
      readOnly = true;
      type = lib.types.package;
      description = "Read-only resulting sorted plan file.";
    };
  };

  config = lib.mkIf cfg.enable (
    let
      variant = type: value: { "@type" = type; } // value;

      plans =
        lib.mapAttrsToList (
          name: value:
          variant "update" {
            object = name;
            value = value;
          }
        ) cfg.singletons
        ++ lib.mapAttrsToList (
          name: value:
          variant (if value.reconcile then "reconcile" else "upsert") {
            object = name;
            matchOn = value.match;
            scope = value.scope;
            value = value.objects;
          }
        ) cfg.objects;

      unsorted = lib.concatMapStringsSep "\n" builtins.toJSON plans;

      sorted =
        pkgs.runCommand "stalwart-provision.ndjson"
          {
            nativeBuildInputs = with pkgs.lua52Packages; [
              lua
              dkjson
            ];
          }
          ''
            gzip -d ${stalwart.package.src}/resources/schema/${
              if lib.versionAtLeast stalwart.package.version "1" && !cfg.enterprise then
                "schema_oss"
              else
                "schema"
            }.json.gz -c > ./schema.json
            lua ${./provision-check-sort.lua} ${lib.escapeShellArg unsorted} $out ./schema.json ${lib.optionalString cfg.reloadSettings "--reload"}
          '';
    in
    {
      assertions = [
        {
          assertion = stalwart.enable;
          message = "<option>services.stalwart.provision</option> requires <option>services.stalwart.enable</option> to be true";
        }
        {
          # local: or an API key
          assertion = stalwart.admin.enable || cfg.apiKeyFile != null;
          message = "<option>services.stalwart.provision</option> requires <option>services.stalwart.admin.enable</option> to be true, or <option>services.stalwart.provision.apiKeyFile</option>";
        }
        {
          assertion = lib.versionAtLeast stalwart.package.version "0.16";
          message = "<option>services.stalwart.provision</option> requires <option>services.stalwart.package</option> to be at least version 0.16";
        }
      ];

      services.stalwart.provision.result = sorted;

      systemd.services.stalwart-provision = {
        description = "Stalwart Configuration Provisioning";
        wantedBy = [ "multi-user.target" ];
        partOf = [ "stalwart.service" ];
        after = [ "stalwart.service" ];
        bindsTo = [ "stalwart.service" ];
        serviceConfig = {
          Type = "oneshot";
          # local: plus the API key
          LoadCredential =
            config.systemd.services.stalwart.serviceConfig.LoadCredential
            ++ lib.optional (cfg.apiKeyFile != null) "provision-api-key:${cfg.apiKeyFile}";
          TimeoutSec = lib.mkIf (cfg.timeout != null) cfg.timeout;

          # stalwart does not currently notify systemd that it has started
          # see https://github.com/stalwartlabs/stalwart/pull/2383
          ExecStart = pkgs.writeShellScript "stalwart-provision" ''
            while :; do
              # local: strip a trailing slash (`//healthz/live` is a 404, and
              # the loop would spin forever); authenticate with the API key
              # when one is set.
              for url in ${lib.join " " (map (u: lib.escapeShellArg (lib.removeSuffix "/" u)) cfg.urls)}; do
                if ${pkgs.curl}/bin/curl --fail $url/healthz/live &>/dev/null; then
                  echo "connection to $url succeeded, attempting to provision onto it"
                  ${
                    if cfg.apiKeyFile != null then
                      "STALWART_URL=$url STALWART_TOKEN=`systemd-creds cat provision-api-key`"
                    else
                      "STALWART_URL=$url STALWART_USER=${lib.escapeShellArg stalwart.admin.username} STALWART_PASSWORD=`systemd-creds cat ${stalwart.admin.username}`"
                  } ${lib.getExe cfg.package} apply --file ${sorted}
                  exit
                fi
                sleep 0.25
              done
            done
          '';
          # local: STALWART_USER moved into ExecStart (the CLI rejects it next
          # to an API key)
        };
      };
    }
  );
  meta = {
    maintainers = with lib.maintainers; [
      hexstella
    ];
    # meta.doc omitted, shares the main stalwart module documentation
  };
}
