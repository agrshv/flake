# Luciole, noctalia's file manager. It is also the Open/Save dialog of every
# app that goes through the FileChooser portal; that, and the GVfs it needs
# for Trash and remote folders, are system config (hosts/common/desktop.nix).
{
  programs.luciole.enable = true;

  # Folders ("Show in folder", `xdg-open ~/Downloads`) open in Luciole.
  xdg.mimeApps.defaultApplications."inode/directory" = [ "dev.noctalia.luciole.desktop" ];
}
