#!/usr/bin/env bash
# Additive Ubuntu server baseline. Run from the directory containing bash-extras.sh.
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ./install-baseline.sh [--upgrade] [--docker] [--no-auto-reboot] [--user USER] [--no-shell]
  --upgrade         Reapply managed baseline without replacing legacy dotfiles.
  --docker          Install official Docker Engine and Compose on a new Docker host.
  --no-auto-reboot   Set a persistent automatic reboot hold.
  --user USER        Configure this existing user's Bash startup (default: invoking user).
  --no-shell         Do not modify a user's Bash startup.
EOF
}

want_docker=0
hold_reboot=0
want_shell=1
target_user=${SUDO_USER:-$(id -un)}
while (($#)); do
    case "$1" in
        --upgrade) ;;
        --docker) want_docker=1 ;;
        --no-auto-reboot) hold_reboot=1 ;;
        --no-shell) want_shell=0 ;;
        --user) shift; target_user=${1:?Missing user name} ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
if [[ $EUID != 0 ]]; then
    args=(--user "$target_user")
    ((want_docker)) && args+=(--docker)
    ((hold_reboot)) && args+=(--no-auto-reboot)
    ((want_shell)) || args+=(--no-shell)
    exec sudo bash "$here/install-baseline.sh" "${args[@]}"
fi
source /etc/os-release
[[ ${ID:-} == ubuntu ]] || { echo 'Ubuntu only.' >&2; exit 1; }
[[ -d /run/systemd/system ]] || { echo 'Running systemd required.' >&2; exit 1; }
if ((want_shell)); then
    getent passwd "$target_user" >/dev/null || { echo 'Unknown target user.' >&2; exit 1; }
    [[ -r "$here/bash-extras.sh" ]] || { echo 'Missing bash-extras.sh.' >&2; exit 1; }
fi
for file in system-status.py dotupdate.sh VERSION; do
    [[ -r "$here/$file" ]] || { echo "Missing $file." >&2; exit 1; }
done
export DEBIAN_FRONTEND=noninteractive
install -d -m 0755 /etc/dotfiles /usr/local/sbin /usr/local/share/dotfiles
backup_dir=$(mktemp -d /etc/dotfiles/backup.XXXXXXXX)
chmod 0700 "$backup_dir"
backup() {
    local f=$1
    if [[ -e $f || -L $f ]]; then
        mkdir -p "$backup_dir$(dirname "$f")"
        cp -a -- "$f" "$backup_dir$f"
    fi
}
write_file() {
    local path=$1 mode=$2 tmp
    mkdir -p -- "$(dirname "$path")"
    backup "$path"
    tmp=$(mktemp "$(dirname "$path")/.dotfiles.XXXXXXXX")
    cat > "$tmp"
    chmod "$mode" "$tmp"
    mv -fT -- "$tmp" "$path"
}

# Do not assume every optional tool exists on every Ubuntu release/architecture.
apt-get update
apt-get install -y unattended-upgrades ca-certificates curl psmisc
packages=(nano htop net-tools dnsutils iputils-ping traceroute
          wget tree rsync zip unzip git lsof jq tmux bash-completion)
# Python is required for the read-only system status and APT history helpers.
apt-get install -y python3 git
# Optional list excludes unavailable packages and packages with no installation candidate.
selected=()
for pkg in "${packages[@]}"; do
    candidate=$(LC_ALL=C apt-cache policy "$pkg" | awk '/^[[:space:]]*Candidate:/ && !found {print $2; found=1}')
    if [[ -n $candidate && $candidate != '(none)' ]]; then
        selected+=("$pkg")
    else
        printf 'Skipping unavailable package: %s\n' "$pkg"
    fi
done
if ((${#selected[@]})); then
    apt-get install -y --no-install-recommends "${selected[@]}"
fi

write_file /etc/apt/apt.conf.d/zz-dotfiles-periodic 0644 <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Download-Upgradeable-Packages "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF
write_file /etc/apt/apt.conf.d/zz-dotfiles-maintenance 0644 <<'EOF'
Unattended-Upgrade::Allowed-Origins {
    "${distro_id}:${distro_codename}";
    "${distro_id}:${distro_codename}-security";
    "${distro_id}:${distro_codename}-updates";
};
Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";
Unattended-Upgrade::Remove-New-Unused-Dependencies "true";
Unattended-Upgrade::Remove-Unused-Dependencies "false";
Unattended-Upgrade::Automatic-Reboot "false";
EOF
# Older local configuration remains in place. Inspect apt-config dump for additional origins.
write_file /etc/systemd/system/apt-daily.timer.d/90-dotfiles.conf 0644 <<'EOF'
[Timer]
OnCalendar=
OnCalendar=*-*-* 22:00:00
RandomizedDelaySec=2h
FixedRandomDelay=false
AccuracySec=1s
Persistent=false
EOF
write_file /etc/systemd/system/apt-daily-upgrade.timer.d/90-dotfiles.conf 0644 <<'EOF'
[Timer]
OnCalendar=
OnCalendar=*-*-* 00:00:00
RandomizedDelaySec=2h
FixedRandomDelay=false
AccuracySec=1s
Persistent=false
EOF
write_file /usr/local/sbin/dotfiles-auto-reboot 0755 <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
log() { printf '%s\n' "$*"; }
in_window() { case $(date +%H) in 02|03|04) return 0;; *) return 1;; esac; }
in_window || { log 'Outside reboot window.'; exit 0; }
[[ ! -e /etc/dotfiles/no-auto-reboot ]] || { log 'Reboot hold active.'; exit 0; }
[[ -f /run/reboot-required ]] || { log 'No reboot required.'; exit 0; }
if systemd-detect-virt --container --quiet; then log 'Container; skipping.'; exit 0; fi
# Defer when an update service or a process holding an APT/DPKG lock file is detected.
for service in apt-daily.service apt-daily-upgrade.service; do
    state=$(systemctl show -p ActiveState --value "$service")
    case $state in active|activating|reloading|deactivating)
        log "$service is busy; deferring reboot."; exit 0;; esac
done
if fuser -s /var/lib/dpkg/lock /var/lib/dpkg/lock-frontend /var/lib/apt/lists/lock /var/cache/apt/archives/lock 2>/dev/null; then
    log 'APT/DPKG lock file in use; deferring reboot.'; exit 0
fi
# Respect explicit block-mode shutdown inhibitors, if readable.
if systemd-inhibit --list --no-legend --no-pager 2>/dev/null | awk '$NF == "block" && /shutdown/ {found=1} END {exit !found}'; then
    log 'Shutdown inhibitor present; deferring reboot.'; exit 0
fi
in_window && [[ ! -e /etc/dotfiles/no-auto-reboot && -f /run/reboot-required ]] || exit 0
log 'Reboot required; initiating scheduled reboot.'
if [[ -r /run/reboot-required.pkgs ]]; then cat /run/reboot-required.pkgs; fi
systemctl --no-block reboot
EOF
write_file /etc/systemd/system/dotfiles-reboot.service 0644 <<'EOF'
[Unit]
Description=Dotfiles conditional maintenance reboot

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/dotfiles-auto-reboot
EOF
write_file /etc/systemd/system/dotfiles-reboot.timer 0644 <<'EOF'
[Unit]
Description=Dotfiles randomized daily reboot check

[Timer]
OnCalendar=*-*-* 02:00:00
RandomizedDelaySec=3h
FixedRandomDelay=false
AccuracySec=1s
Persistent=false
Unit=dotfiles-reboot.service

[Install]
WantedBy=timers.target
EOF
if ((hold_reboot)); then touch /etc/dotfiles/no-auto-reboot; fi
systemd-analyze verify /etc/systemd/system/dotfiles-reboot.service /etc/systemd/system/dotfiles-reboot.timer
systemctl daemon-reload
systemctl enable apt-daily.timer apt-daily-upgrade.timer
systemctl restart apt-daily.timer apt-daily-upgrade.timer
if systemd-detect-virt --container --quiet; then
    systemctl disable --now dotfiles-reboot.timer 2>/dev/null || true
else
    systemctl enable dotfiles-reboot.timer
    systemctl restart dotfiles-reboot.timer
fi

# Opt-in Docker installation; do not migrate existing Docker/containerd installations.
install_docker() {
    if systemd-detect-virt --container --quiet; then
        echo 'Docker setup skipped inside container.'; return 0
    fi
    if command -v docker >/dev/null || command -v containerd >/dev/null || command -v runc >/dev/null; then
        echo 'Existing Docker/container runtime detected. No migration or removal performed.'
        if command -v docker >/dev/null; then docker --version; docker compose version || true; fi
        return 0
    fi
    # Refuse alternate or stale repository configuration rather than create duplicate sources.
    if grep -Rqs 'download.docker.com/linux/ubuntu' /etc/apt/sources.list /etc/apt/sources.list.d/; then
        echo 'Existing Docker APT repository detected; inspect it before installing Docker.'; return 0
    fi
    local codename=${UBUNTU_CODENAME:-${VERSION_CODENAME:-}} arch keytmp
    [[ -n $codename ]] || { echo 'Ubuntu codename unavailable.' >&2; return 1; }
    arch=$(dpkg --print-architecture)
    install -d -m 0755 /etc/apt/keyrings
    keytmp=$(mktemp)
    if ! curl --fail --silent --show-error --location --proto '=https' https://download.docker.com/linux/ubuntu/gpg -o "$keytmp"; then
        rm -f "$keytmp"; return 1
    fi
    write_file /etc/apt/keyrings/docker.asc 0644 < "$keytmp"
    rm -f "$keytmp"
    write_file /etc/apt/sources.list.d/docker.sources 0644 <<EOF
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: $codename
Components: stable
Architectures: $arch
Signed-By: /etc/apt/keyrings/docker.asc
EOF
    apt-get update
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    systemctl enable --now docker.service
    docker --version
    docker compose version
}
if ((want_docker)); then install_docker; fi

write_file /usr/local/share/dotfiles/system-status.py 0755 < "$here/system-status.py"
write_file /usr/local/bin/dotupdate 0755 < "$here/dotupdate.sh"
if ((want_shell)); then
    write_file /usr/local/share/dotfiles/bash-extras.sh 0644 < "$here/bash-extras.sh"
    # Edit Bash startup as the target user, not as root. Preserve existing prompt and files.
    runuser -u "$target_user" -- bash -c '
        set -euo pipefail
        home=$(getent passwd "$(id -un)" | cut -d: -f6)
        rc="$home/.bashrc"
        line="[[ -r /usr/local/share/dotfiles/bash-extras.sh ]] && source /usr/local/share/dotfiles/bash-extras.sh"
        if ! grep -Fqx -- "$line" "$rc" 2>/dev/null; then
            if [[ -e $rc ]]; then cp -p -- "$rc" "$(mktemp "$home/.bashrc.dotfiles-backup.XXXXXXXX")"; fi
            printf "\n# Dotfiles maintenance and helper commands\n%s\n" "$line" >> "$rc"
        fi
    '
fi
version=$(cat "$here/VERSION")
commit=$(git -c safe.directory="$here" -C "$here" rev-parse --short HEAD 2>/dev/null || true)
printf '%s%s\n' "$version" "${commit:+ / $commit}" | write_file /etc/dotfiles/version 0644
printf '\nSystem configuration backups: %s\n' "$backup_dir"
systemctl list-timers --all apt-daily.timer apt-daily-upgrade.timer dotfiles-reboot.timer
printf '\nReview effective origins: apt-config dump | grep -E "Allowed-Origins|Origins-Pattern"\n'
printf 'Open a new Bash session and run dothelp.\n'
