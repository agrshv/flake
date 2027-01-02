# Installing a host

Every host shares one disk layout (`hosts/common/disko.nix`: GPT, 1G ESP,
LUKS2 root, btrfs subvolumes) and is installed from this flake on GitHub. The
ISO is only a bootstrap: it boots the hardware, joins the network and accepts
the personal SSH key. It never embeds the config, so it does not go stale.

The private `work` input (`git+ssh://git@github.com/agrshv/flake-work.git`) is
fetched during evaluation, so wherever the evaluation runs needs your GitHub
SSH key — that is what decides which path below you take.

## 0. Build and boot the ISO (once per release)

```sh
nix build .#installer-iso
lsblk -d -o NAME,SIZE,MODEL,TRAN      # identify the USB stick
sudo dd if=result/iso/nixos-minimal-*.iso of=/dev/sdX bs=4M status=progress oflag=sync
```

Firmware: **disable Secure Boot** (the ISO is not Microsoft-signed; ASUS: F2 →
Security → Secure Boot). Boot the stick. The `nixos` user is auto-logged-in on
the console and reachable as `ssh nixos@<ip>` (key only, passwordless sudo).

```sh
nmtui          # join Wi-Fi if not on a cable
ip -4 a        # note the IP
```

## Path A — from a second machine with nixos-anywhere (preferred)

The closure is **built on the driving machine and pushed over SSH**: the target
needs no internet access of its own and no GitHub key. The driving machine
needs the flake checked out, Bitwarden unlocked with its SSH agent enabled
(`ssh-add -l` lists the personal key), and to be on the same network.

```sh
cd ~/Documents/flake && git pull

# LUKS passphrase file: the exact bytes are the passphrase — no trailing newline.
read -rs pw && printf '%s' "$pw" > /tmp/disk.key && unset pw

nix run github:nix-community/nixos-anywhere -- \
  --flake .#swift \
  --generate-hardware-config nixos-facter ./hosts/swift/facter.json \
  --disk-encryption-keys /tmp/disk.key /tmp/disk.key \
  --target-host nixos@<target-ip>

shred -u /tmp/disk.key
git commit -am "chore(swift): regenerate facter report" && git push
```

`--generate-hardware-config` runs `nixos-facter` on the live target and writes
its hardware report into the checkout before installing — use it whenever the
hardware changed since the report was last generated. Each host reads
`hosts/<host>/facter.json` (wired up in `flake.nix`); there is no
`hardware-configuration.nix`.

Target disk is `disko.devices.disk.main.device`. The shared default is
`/dev/nvme0n1`; a host whose disk differs — or that gets installed next to a
removable stick worth not formatting — pins its real `/dev/disk/by-id/…` in its
own `default.nix`, as `swift` does. Find the path on the live target with
`ls -l /dev/disk/by-id/ | grep -v -e part -e wwn -e eui`.

nixos-anywhere cannot install the machine it runs on, and its no-USB kexec mode
needs a **wired** interface on the target (the RAM installer has no Wi-Fi
credentials). Wi-Fi-only laptop → boot the ISO and use Path A from another
machine, or Path B.

## Path B — single machine, at the console with disko-install

`disko-install` (same pinned disko as the hosts) formats and installs in one
step; `--disk main <dev>` overrides the device in the config. Evaluation runs
on the target, so it needs the `work` input: carry a copy of the `flake-work`
repo on a stick (it holds only sops-encrypted secrets) and point the lock at it.

```sh
git clone https://github.com/agrshv/flake && cd flake
nix flake lock --override-input work path:/run/media/nixos/<stick>/flake-work

# refresh the hardware report from this machine
sudo nix run --inputs-from . nixpkgs#nixos-facter -- -o hosts/swift/facter.json
git add -A

read -rs pw && printf '%s' "$pw" | sudo tee /tmp/disk.key >/dev/null && unset pw
lsblk -d -o NAME,SIZE,MODEL,SERIAL
sudo disko-install --flake .#swift      # host pins its disk; no --disk needed
```

Alternative to the stick: `ssh -A nixos@<ip>` from a machine whose agent has
the GitHub key, then `sudo -E disko-install --flake github:agrshv/flake#swift`
(`-E` keeps `SSH_AUTH_SOCK` for root). Commit the regenerated facter report
from the installed system afterwards.

## drake — Oracle Cloud Ampere VM (aarch64)

drake skips the shared layout: no LUKS (headless cloud box, no TPM) and its
own `hosts/drake/disko.nix` targeting `/dev/sda`. No ISO either —
nixos-anywhere kexecs the running OS into a RAM installer over SSH.

Two things the tailnet-only access path forces:

1. **Install over the public IP.** kexec kills tailscale with the old OS, so the
   OCI subnet's security list must allow TCP 22 (infra repo, `oci/network.tf`,
   or a rule added in the console) and the instance must have a public IP
   attached for the duration of the install.
2. **Carry the state across.** These go into `--extra-files`:
   - **`/var/lib/headscale`**: drake *is* the tailnet's control server. Without
     its database and keys every device has to register again, with new
     addresses (`hosts/common/tailnet.nix`).
   - `/var/lib/tailscale`, so drake rejoins as the same node at 100.64.0.1
     without a new key.
   - On a reinstall, **`/var/lib/sops-nix`**, or the age key changes and no
     sops secret decrypts — same failure mode as magpie, `secrets/drake.yaml`
     included — plus **`/etc/ssh`**, so the host key that `known_hosts` pins
     stays.

   Stalwart's store must be restored the same way (or from a backup) before
   it first starts, or it initialises an empty mail store. All of these are
   in drake's restic backup (`hosts/drake/restic.nix`) if the old OS is gone.

The box can't be built for from an x86 machine without emulation, so
`--build-on-remote` builds the closure in the RAM installer on the target.

```sh
cd ~/Documents/flake && git pull

# Preserve the control server and the node identity from the old OS
# (before kexec!), with headscale stopped so its sqlite is consistent.
ssh drake sudo systemctl stop headscale
mkdir -p /tmp/drake-extra/var/lib
ssh drake sudo tar -C /var/lib -cf - headscale tailscale | tar -C /tmp/drake-extra/var/lib -xf -

nix run github:nix-community/nixos-anywhere -- \
  --flake .#drake \
  --generate-hardware-config nixos-facter ./hosts/drake/facter.json \
  --extra-files /tmp/drake-extra \
  --build-on-remote \
  --target-host root@<public-ip>

git commit -am "chore(drake): regenerate facter report" && git push
```

Day-2 deploys go through deploy-rs (see "Day-2 deploys"): `nix run .#deploy -- .#drake`.

Break-glass: OCI web console → Instance → Console Connection (serial console
is on the kernel cmdline); log in as `agrshv` with the "drake sudo" password
from Bitwarden.

Ports are gated twice: the NixOS firewall *and* the OCI subnet's security
list. Opening one without the other is the usual reason something is
unreachable. drake opens 25/443/465/993 (stalwart), 2443 (ntfy's old port),
udp/3478 (headscale's STUN), udp/34197 (factorio) and udp/41641 (tailscale)
publicly; SSH (22) and 4190 (ManageSieve) are tailnet-only.

Alerts: any unit can page you by adding
`onFailure = [ "ntfy-alert@<unit>.service" ];` (`ntfy-ok@` for successes) —
both are defined in `hosts/drake/ntfy.nix` and post to the `alerts` topic on
https://ntfy.agrshv.dev. Subscribe in the ntfy app with the `agrshv`
login ("drake ntfy" in Bitwarden); the server is `deny-all`, so an
unauthenticated client sees nothing.

Backups go to the same B2 bucket as magpie under a `/drake` prefix, with
their own key and repo password. The module installs a wrapper that carries
the repository, password and S3 credentials — use it rather than plain
`restic` (passing `-r` on top of it errors out):

```sh
sudo restic-drake snapshots
sudo restic-drake restore latest --target /restore --include /var/lib/stalwart-v1
```

## First boot

Log in as `agrshv` with the **workstation bootstrap** password from Bitwarden
(set as `initialHashedPassword` in `hosts/common/desktop.nix`; it only applies
at user creation, so run `passwd` if you want a different one). Then, in this
order:

```sh
# 1. Bitwarden Desktop autostarts: Settings → enable "SSH agent". Then:
ssh-add -l                                   # personal key served from the vault
echo $SSH_AUTH_SOCK                          # ~/.bitwarden-ssh-agent.sock

# 2. sops age key: a standalone post-quantum identity (`age-keygen -pq`), kept
#    in Bitwarden as the "sops age key" note. Paste its AGE-SECRET-KEY-… line
#    into the file; nothing touches disk outside it.
mkdir -p ~/.config/sops/age
(umask 077; cat > ~/.config/sops/age/keys.txt)   # paste, then Ctrl-D

# 3. The flake checkout `nh` expects
git clone ssh://forgejo@git.agrshv.dev/agrshv/flake.git ~/Documents/flake
nh os switch                                 # applies sops secrets now that the key exists

# 4. TPM2 + PIN unlock as an extra LUKS slot, after Secure Boot is enabled with
#    the own keys (PCR 7 is the Secure Boot state; enrolling before that binds
#    to the wrong state). Must run from the installed system, not the ISO.
sudo systemd-cryptenroll /dev/disk/by-partlabel/disk-main-luks --tpm2-device=auto --tpm2-pcrs=7 --tpm2-with-pin=yes
```

The host already has `crypttabExtraOpts = [ "tpm2-device=auto" ];`, so the
next boot asks for the PIN. Keep the passphrase (or a recovery key from
`systemd-cryptenroll --recovery-key`) as the fallback.

Browser: enable Bitwarden's browser integration in the app (it installs its own
native-messaging manifest).

## Renaming the login user on an existing host

Every host uses `me.user` (`hosts/common/me.nix`, uid 1000). Switching a live
host to a new name **without** the step below creates a second user and
leaves the old one untouched. Do it from a root shell that is not the user's
own session (e.g. a root console/tty — root SSH login is disabled):

```sh
usermod -l agrshv -d /home/agrshv -m d3spair
# `isNormalUser` puts the account in the shared `users` group, so there is no
# per-user group to rename. Then, as agrshv:
nh os switch
```

`usermod` refuses while the account still has running processes, so on a
headless box either work from the physical console or clear the sessions first:

```sh
loginctl terminate-user d3spair && pkill -u d3spair
```

## Day-2 deploys

```sh
nh os switch                         # this machine
nix run .#deploy -- .#magpie    # one server
nix run .#deploy -- .#drake
nix run .#deploy -- .                # both servers
```

The servers go through deploy-rs (`deploy` in `flake.nix`). It evaluates
locally, logs in as your user (root login is disabled), builds on the server
itself, and asks once for its sudo password (Bitwarden: "home-server sudo" /
"drake sudo"). After activation it has to reach the box again within 30s or the
box rolls itself back to the previous generation, so a firewall, SSH or tailnet
mistake can't lock you out. The app passes `--skip-checks`: deploy-rs would
otherwise run a plain `nix flake check` first, building every host locally.

Hardware reports: after a hardware change, regenerate the host's report on the
host and commit it:

```sh
sudo nix run nixpkgs#nixos-facter -- -o facter.json   # then copy to hosts/<host>/facter.json
```

Run these as your user, not root: the `work` input is fetched with your agent.
