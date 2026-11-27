#!/usr/bin/env bash
set -euo pipefail

script=$(realpath "$(dirname "$0")/video-backup.sh")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" SUDO= FSTAB="$tmp/fstab" CREDS="$tmp/creds" MOUNT="$tmp/mnt"
export CALLS="$tmp/calls" STATE="$tmp/state"
mkdir -p "$STATE" "$HOME" "$tmp/bin"
printf '//nas/share\n' >"$FSTAB"
printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/mount.cifs"
printf '#!/bin/sh\nprintf "%%s\\n" "${MOCK_FSTYPE:-cifs}"\n' >"$tmp/bin/findmnt"
chmod 755 "$tmp/bin/mount.cifs" "$tmp/bin/findmnt"
export PATH="$tmp/bin:$PATH" MOCK_FSTYPE=cifs

systemctl() {
    local action
    if [[ ${1:-} == --user ]]; then action=${2:-}; else action=${1:-}; fi
    case $action in
        daemon-reload) printf 'reload\n' >>"$CALLS" ;;
        is-enabled|is-active) [[ -f $STATE/$action ]] ;;
        enable) printf 'enable\n' >>"$CALLS"; touch "$STATE/is-enabled" ;;
        start) printf 'start\n' >>"$CALLS"; touch "$STATE/is-active" ;;
        restart) printf 'restart\n' >>"$CALLS"; touch "$STATE/is-active" ;;
        *) return 1 ;;
    esac
}
loginctl() {
    case ${1:-} in
        show-user) printf 'no\n' ;;
        enable-linger) printf 'linger\n' >>"$CALLS" ;;
    esac
}
export -f systemctl loginctl

src="$HOME/Videos"
dest="$MOUNT/Personal/Botond/Media/Recordings/vid"
mkdir -p "$src" "$dest"
printf 'old\n' >"$src/old.mkv"
printf 'v2\n' >"$src/changed.mkv"
printf 'new\n' >"$src/fresh.mkv"
printf 'old\n' >"$dest/old.mkv"
printf 'v1x\n' >"$dest/changed.mkv"
printf 'stale\n' >"$dest/fresh.mkv"
printf 'gone\n' >"$dest/extra.mkv"
touch -d '2 hours ago' "$src/old.mkv" "$src/changed.mkv" \
    "$dest/old.mkv" "$dest/changed.mkv" "$dest/extra.mkv"
touch -d '30 minutes ago' "$src/fresh.mkv" "$dest/fresh.mkv"

printf 'u\np\n' | bash "$script"
[[ -f $HOME/.config/video-backup/config ]]
[[ -f $HOME/.local/bin/video-backup ]]
[[ -f $HOME/.config/systemd/user/video-backup.service ]]
[[ -f $HOME/.config/systemd/user/video-backup.timer ]]
grep -q 'MIN_AGE_MINUTES=60' "$HOME/.config/video-backup/config"
grep -q 'OnCalendar=hourly' "$HOME/.config/systemd/user/video-backup.timer"
grep -q 'ExecStart=%h/.local/bin/video-backup --run' "$HOME/.config/systemd/user/video-backup.service"
[[ $(stat -c %a "$CREDS") == 600 ]]
grep -q '^username=' "$CREDS"
[[ $(grep -c ' cifs ' "$FSTAB") -eq 1 ]]
grep -q "x-systemd.automount" "$FSTAB"
grep -q "enable" "$CALLS"
grep -q "start" "$CALLS"
grep -q "linger" "$CALLS"

cp "$FSTAB" "$tmp/fstab.first"
timer_mtime=$(stat -c %y "$HOME/.config/systemd/user/video-backup.timer")
config_mtime=$(stat -c %y "$HOME/.config/video-backup/config")
printf 'u\np\n' | bash "$script"
cmp "$FSTAB" "$tmp/fstab.first"
[[ $(stat -c %y "$HOME/.config/systemd/user/video-backup.timer") == "$timer_mtime" ]]
[[ $(stat -c %y "$HOME/.config/video-backup/config") == "$config_mtime" ]]

"$HOME/.local/bin/video-backup" --run >"$tmp/out"
grep -q 'changed.mkv' "$tmp/out"
grep -q 'pruned old.mkv' "$tmp/out"
[[ $(<"$dest/changed.mkv") == v2 ]]
[[ -e $dest/extra.mkv ]]
[[ $(<"$dest/fresh.mkv") == stale ]]
[[ $(<"$dest/old.mkv") == old ]]
[[ ! -e $src/old.mkv ]]
[[ ! -e $src/changed.mkv ]]
[[ $(<"$src/fresh.mkv") == new ]]

printf 'guard\n' >"$src/guard.mkv"
touch -d '2 hours ago' "$src/guard.mkv"
if MOCK_FSTYPE=ext4 "$HOME/.local/bin/video-backup" --run 2>/dev/null; then
    printf 'backup accepted a non-cifs destination\n' >&2
    exit 1
fi
[[ -e $src/guard.mkv ]]
[[ ! -e $dest/guard.mkv ]]
rm "$src/guard.mkv"

rm -rf "$dest"
if "$HOME/.local/bin/video-backup" --run 2>/dev/null; then
    printf 'backup accepted a missing destination\n' >&2
    exit 1
fi

printf 'ok\n'
