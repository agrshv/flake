# Servers only (mkServer in ../../flake.nix): sudo without a password, so a
# deploy doesn't stop to ask for it. The password guarded little here: the
# login user gets in with the SSH key only (no password or keyboard-interactive
# auth, ./nixos.nix), and @wheel is a trusted nix user, root-equivalent in all
# but name. Whoever holds the key is root either way; the laptop keeps its
# sudo password.
{
  security.sudo.wheelNeedsPassword = false;
}
