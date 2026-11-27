#!/usr/bin/env bash
set -euo pipefail

name=video-backup
config_dir="$HOME/.config/$name"
config_file="$config_dir/config"
bin="$HOME/.local/bin/$name"
units="$HOME/.config/systemd/user"

# Defaults for this job; override with flags at setup time.
SRC=${SRC:-$HOME/Videos}
SERVER=${SERVER:-truenas-scale}
SHARE=${SHARE:-general}
SUBPATH=${SUBPATH:-Personal/Botond/Media/Recordings/vid}
MOUNT=${MOUNT:-/mnt/truenas}
MIN_AGE_MINUTES=${MIN_AGE_MINUTES:-60}

CREDS=${CREDS:-/etc/smb-credentials-truenas}
FSTAB=${FSTAB:-/etc/fstab}
SUDO=${SUDO-sudo}
read -ra sudo_cmd <<<"$SUDO"

usage() {
    cat <<'EOF'
Usage: video-backup.sh [options]

Copy a local video directory to an SMB share via a cifs automount and an
hourly systemd user timer. Only files older than MIN_AGE_MINUTES (default 60)
are copied; after a successful run those files are deleted locally once the
destination copy matches in size and mtime. The destination is append-only
and is never pruned.

  --src PATH        Source directory (default: ~/Videos)
  --server HOST     SMB server (default: truenas-scale)
  --share NAME      SMB share (default: general)
  --subpath PATH    Path inside the share (default: Personal/Botond/Media/Recordings/vid)
  --mount PATH      Local mount point (default: /mnt/truenas)
  --smb-user NAME   SMB username; prompted if the credentials file is missing
  --help            Show this help

Run as the user who should own the timer, not as root; sudo is used for the
root-only steps and may prompt once.
EOF
}

log() { printf '[INF] %s\n' "$*"; }
warn() { printf '[WAR] %s\n' "$*" >&2; }
die() { printf '[ERR] %s\n' "$*" >&2; exit 1; }

require_mount() {
    timeout 30 test -d "$DEST" || die "destination missing or unreachable: $DEST"
    findmnt -n -o FSTYPE -M "$MOUNT" | grep -qx cifs ||
        die "$MOUNT is not a mounted cifs share"
}

prune() {
    local file rel dst ssz smt dsz dmt
    while IFS= read -r -d '' file; do
        rel=${file#"$SRC"/}
        dst="$DEST/$rel"
        [[ -f $dst ]] || continue
        read -r ssz smt < <(stat -c '%s %Y' -- "$file") || continue
        read -r dsz dmt < <(stat -c '%s %Y' -- "$dst") || continue
        (( ssz == dsz )) || continue
        (( smt - dmt < 3 && dmt - smt < 3 )) || continue
        if rm -f -- "$file"; then printf 'pruned %s\n' "$rel"; fi
    done < <(find "$SRC" -type f -mmin "+$MIN_AGE_MINUTES" -print0)
    find "$SRC" -mindepth 1 -type d -empty -delete
}

backup() {
    [[ -r $config_file ]] || die "not configured; run $0 without --run first"
    # shellcheck disable=SC1090
    source "$config_file"
    : "${MIN_AGE_MINUTES:=60}"
    [[ -d $SRC ]] || die "source missing: $SRC"
    require_mount

    recent_list=$(mktemp)
    trap 'rm -f "$recent_list"' EXIT
    # Excluded (recent) files are neither transferred nor pruned, so a
    # recording still being written is never half-copied.
    find "$SRC" -type f -mmin "-$MIN_AGE_MINUTES" -printf '%P\n' >"$recent_list"
    local rc=0
    rsync -rtv --modify-window=2 --exclude-from="$recent_list" \
        "$SRC/" "$DEST/" || rc=$?
    (( rc == 0 || rc == 24 )) || die "rsync failed with status $rc"
    (( rc == 0 )) || warn "some source files vanished during the run (rsync 24)"
    if (( rc == 0 )); then
        require_mount
        prune
    fi
    printf 'backup complete: %s -> %s\n' "$SRC" "$DEST"
}

if [[ ${1:-} == --run && $# == 1 ]]; then
    backup
    exit
fi

(( EUID != 0 )) || die "run as your user, not root (sudo is used internally)"
for cmd in rsync find findmnt sudo systemctl; do
    command -v "$cmd" >/dev/null 2>&1 || die "required command not found: $cmd"
done

smb_user=''
while (( $# )); do
    case $1 in
        --src|--server|--share|--subpath|--mount|--smb-user)
            (( $# >= 2 )) && [[ -n $2 ]] || { usage >&2; exit 2; }
            case $1 in
                --src) SRC=$2 ;;
                --server) SERVER=$2 ;;
                --share) SHARE=$2 ;;
                --subpath) SUBPATH=$2 ;;
                --mount) MOUNT=$2 ;;
                --smb-user) smb_user=$2 ;;
            esac
            shift 2 ;;
        --help|-h) usage; exit ;;
        *) usage >&2; exit 2 ;;
    esac
done

[[ -d $SRC ]] || die "source directory not found: $SRC"
SUBPATH=${SUBPATH#/}; SUBPATH=${SUBPATH%/}
DEST="$MOUNT/$SUBPATH"

if ! command -v mount.cifs >/dev/null 2>&1; then
    log "installing cifs-utils"
    "${sudo_cmd[@]}" apt-get install -y cifs-utils
fi

if [[ ! -s $CREDS ]]; then
    while [[ -z $smb_user ]]; do
        read -rp "SMB username: " smb_user
    done
    IFS= read -rsp "SMB password for $smb_user: " smb_pass
    printf '\n'
    cred_tmp=$(mktemp)
    chmod 600 "$cred_tmp"
    printf 'username=%s\npassword=%s\n' "$smb_user" "$smb_pass" >"$cred_tmp"
    unset smb_pass
    "${sudo_cmd[@]}" install -m 600 "$cred_tmp" "$CREDS"
    rm -f "$cred_tmp"
    log "wrote $CREDS"
else
    log "using existing $CREDS"
fi

"${sudo_cmd[@]}" mkdir -p "$MOUNT"
fstab_line="//$SERVER/$SHARE $MOUNT cifs credentials=$CREDS,uid=$(id -u),gid=$(id -g),iocharset=utf8,file_mode=0644,dir_mode=0755,_netdev,nofail,x-systemd.automount,x-systemd.idle-timeout=10min 0 0"
existing=$(awk -v m="$MOUNT" 'NF >= 2 && $1 !~ /^#/ && $2 == m' "$FSTAB" 2>/dev/null || true)
if [[ $existing == "$fstab_line" ]]; then
    log "fstab entry already present"
elif [[ -n $existing ]]; then
    warn "$FSTAB already has a different entry for $MOUNT; leaving it unchanged"
else
    printf '# homelab-public: %s\n%s\n' "$name" "$fstab_line" |
        "${sudo_cmd[@]}" tee -a "$FSTAB" >/dev/null
    log "added fstab entry for $MOUNT"
fi
"${sudo_cmd[@]}" systemctl daemon-reload
"${sudo_cmd[@]}" systemctl start "$(systemd-escape -p --suffix=automount "$MOUNT")" ||
    warn "could not start the automount unit; the share will mount on first access"

mkdir -p "$config_dir" "$HOME/.local/bin" "$units"
config_text=$(printf 'SRC=%q\nDEST=%q\nMIN_AGE_MINUTES=%q\n' "$SRC" "$DEST" "$MIN_AGE_MINUTES")
if [[ ! -f $config_file ]] || [[ $(<"$config_file") != "$config_text" ]]; then
    printf '%s\n' "$config_text" >"$config_file"
    log "wrote $config_file"
fi
if ! cmp -s "$0" "$bin"; then install -m 755 "$0" "$bin"; fi

service="$units/$name.service"
timer="$units/$name.timer"
service_text="[Unit]
Description=Mirror video directory to the SMB share

[Service]
Type=oneshot
ExecStart=%h/.local/bin/video-backup --run"
timer_text="[Unit]
Description=Hourly video backup to the SMB share

[Timer]
OnCalendar=hourly
RandomizedDelaySec=5min
Persistent=true
Unit=video-backup.service

[Install]
WantedBy=timers.target"
changed=0 timer_changed=0
if [[ ! -f $service ]] || [[ $(<"$service") != "$service_text" ]]; then
    printf '%s\n' "$service_text" >"$service"
    changed=1
fi
if [[ ! -f $timer ]] || [[ $(<"$timer") != "$timer_text" ]]; then
    printf '%s\n' "$timer_text" >"$timer"
    changed=1 timer_changed=1
fi
if (( changed )); then systemctl --user daemon-reload; fi
if ! systemctl --user is-enabled --quiet "$name.timer"; then systemctl --user enable "$name.timer"; fi
if (( timer_changed )) && systemctl --user is-active --quiet "$name.timer"; then
    systemctl --user restart "$name.timer"
elif ! systemctl --user is-active --quiet "$name.timer"; then
    systemctl --user start "$name.timer"
fi

if command -v loginctl >/dev/null 2>&1 &&
    [[ $(loginctl show-user "$USER" -p Linger --value 2>/dev/null || true) != yes ]]; then
    "${sudo_cmd[@]}" loginctl enable-linger "$USER"
fi

require_mount
log "installed; timer: systemctl --user list-timers $name.timer"
log "run now: systemctl --user start $name.service && journalctl --user -u $name.service"
