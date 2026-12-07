{
  # Shared cluster for immich, paperless, miniflux, authelia, forgejo,
  # vaultwarden and the *arr stack; each module provisions its own role + db.
  services.postgresql.enable = true;
}
