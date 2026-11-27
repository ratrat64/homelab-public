# homelab-public

Small bootstrap and maintenance scripts for my homelab.

## Structure

- repo root: clone bootstrap helpers
- `scripts/nixos/`: NixOS setup
- `scripts/proxmox/`: Proxmox post-install and cluster recovery
- `scripts/windows/`: Windows setup
- `scripts/wsl/`: WSL setup

## Pull The Repo

Linux/macOS/WSL:

```bash
curl -fsSL https://raw.githubusercontent.com/ratrat64/homelab-public/main/clone-homelab-public.sh | bash
```

PowerShell:

```powershell
irm https://raw.githubusercontent.com/ratrat64/homelab-public/main/clone-homelab-public.ps1 | iex
```

Both commands install `git` if needed and clone the repo into `~/Git/homelab-public`.

## Fast-forward local main branches (Linux/systemd user)

Register individual checkouts, scan roots, or both; scans discover new nested checkouts on every run:

```bash
bash scripts/ubuntu/main-fast-forward.sh --repo ~/Git/project --repo ~/other/notes --scan ~/Git
```

Run the same command later to add repositories or scan roots. The updater and registration lists live in `~/.local/bin/main-fast-forward` and `~/.config/main-fast-forward/{repos,scans}`. The user timer runs every five minutes; inspect it with `systemctl --user status main-fast-forward.timer`, run once with `systemctl --user start main-fast-forward.service`, and see reports with `journalctl --user -u main-fast-forward.service`.

Only local `main` branches with a configured upstream are updated. Dirty `main` worktrees and divergent branches are skipped; branches not checked out in a worktree are advanced without changing files. To remove a registration, delete its line from `~/.config/main-fast-forward/repos` or `~/.config/main-fast-forward/scans`. To uninstall:

```bash
systemctl --user disable --now main-fast-forward.timer
rm ~/.config/systemd/user/main-fast-forward.service ~/.config/systemd/user/main-fast-forward.timer ~/.local/bin/main-fast-forward
rm -r ~/.config/main-fast-forward
systemctl --user daemon-reload
```

## Back up a video directory to a NAS (Linux/systemd user)

```bash
bash scripts/ubuntu/video-backup/video-backup.sh --src ~/Videos
```

Installs `cifs-utils`, prompts once for SMB credentials (stored root-only at `/etc/smb-credentials-truenas`), adds a single `/etc/fstab` automount for `truenas-scale:/general` at `/mnt/truenas`, then installs `~/.local/bin/video-backup` and an hourly systemd user timer. Only files older than 60 minutes are copied. After a successful run, those files are removed from the source once the destination copy matches in size and mtime; files still being recorded stay untouched. The destination is an append-only archive, so deleting files locally does not delete them on the NAS. The job refuses to run unless the destination is a mounted cifs share, so an unmounted share can never cause local files to be pruned.

Change the age threshold in `~/.config/video-backup/config` (`MIN_AGE_MINUTES`) and the schedule in `~/.config/systemd/user/video-backup.timer`. Check the schedule with `systemctl --user list-timers video-backup.timer`, run once with `systemctl --user start video-backup.service`, and read results with `journalctl --user -u video-backup.service`. To uninstall:

```bash
systemctl --user disable --now video-backup.timer
rm ~/.config/systemd/user/video-backup.{service,timer} ~/.local/bin/video-backup
rm -r ~/.config/video-backup
sudo nano /etc/fstab   # remove the "homelab-public: video-backup" entry
systemctl --user daemon-reload
```
