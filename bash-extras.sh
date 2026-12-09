# shellcheck shell=bash
# Source after existing dotfiles. Only interactive shells receive helpers.
[[ $- == *i* ]] || return 0

# Preserve existing prompt and aliases; new commands have a dothelp reference.
shopt -s histappend
HISTSIZE=20000
HISTFILESIZE=50000
HISTCONTROL=ignoreboth:erasedups
HISTTIMEFORMAT="%F %T  "
# Do not overwrite an existing PROMPT_COMMAND (including array forms).
function _dot_history_sync { history -a; history -n; }
if [[ -z ${_DOT_HISTORY_CONFIGURED:-} ]]; then
    if [[ $(declare -p PROMPT_COMMAND 2>/dev/null) == 'declare -a '* ]]; then
        PROMPT_COMMAND+=(_dot_history_sync)
    else
        if [[ -n ${PROMPT_COMMAND:-} ]]; then
            PROMPT_COMMAND=("$PROMPT_COMMAND" _dot_history_sync)
        else
            PROMPT_COMMAND=(_dot_history_sync)
        fi
    fi
    _DOT_HISTORY_CONFIGURED=1
fi

function dothelp {
    cat <<'EOF'
SYSTEM / MAINTENANCE
  health          System status, resource usage and maintenance state
  maintenance     Upcoming automatic update/reboot timers
  reboot-status   Required reboot, hold status and next scheduled check
  reboot-disable  Persistently disable automatic reboots (sudo)
  reboot-enable   Remove reboot hold (sudo; timer must be enabled)
  update-log      Follow unattended-upgrade logs
  apt-history [N] Recent APT transactions, times and package counts
  apt-history-raw Raw current and rotated APT history (sudo)
  dotupdate       Fetch the latest baseline from crawc/dotfiles and upgrade
  reboot-log      Read automatic reboot-check logs
  sysupdate       Interactively refresh and upgrade Ubuntu packages
  pending         List packages with available upgrades (cached metadata)
  failed          Failed systemd units
  service-log UNIT [ARGS]  Read journal for a service
  boot-errors     Warnings/errors from current boot
  topmem / topcpu  Highest resource-consuming processes
  diskusage       Filesystem space and inode utilization
  bigfiles [DIR]  Largest entries on same filesystem (top 20)
  ports           Listening sockets (sudo to see all process names)
  netinfo         Interface addresses and routing table
  dnscheck NAME   DNS A/AAAA results
  tlscheck HOST [PORT]  Certificate subject, issuer, dates
  mkcd DIR        Create a directory and enter it
  pathlist        Print PATH one entry per line
  docker-ps       Docker container overview
  docker-logs SERVICE [ARGS]  Follow Compose logs for a service
  docker-disk     Docker storage usage (read only)
  compose-check   Validate current Compose configuration
  hfind TEXT      Search saved/current command history (literal, ignore case)
  hlast [N]       Show last N history entries (default 25)
  hsearch         Interactive reverse history search (Ctrl-R); use fzf if installed
  dothelp         This command reference
EOF
}
function maintenance { systemctl list-timers --all apt-daily.timer apt-daily-upgrade.timer dotfiles-reboot.timer; }
function reboot-status {
    if [[ -f /run/reboot-required ]]; then
        printf 'Reboot required: YES\n'; [[ ! -r /run/reboot-required.pkgs ]] || cat /run/reboot-required.pkgs
    else printf 'Reboot required: NO\n'; fi
    if [[ -e /etc/dotfiles/no-auto-reboot ]]; then printf 'Automatic reboot: HELD\n';
    elif systemctl is-active --quiet dotfiles-reboot.timer 2>/dev/null; then printf 'Automatic reboot: ENABLED\n';
    else printf 'Automatic reboot: INACTIVE\n'; fi
    systemctl list-timers --all dotfiles-reboot.timer
}
function reboot-disable { sudo touch /etc/dotfiles/no-auto-reboot && printf 'Automatic reboot hold enabled.\n'; }
function reboot-enable { sudo rm -f /etc/dotfiles/no-auto-reboot && reboot-status; }
function update-log { sudo tail -n 50 -F /var/log/unattended-upgrades/unattended-upgrades.log; }
function reboot-log { sudo journalctl -u dotfiles-reboot.service --no-pager -n 100; }
function sysupdate { sudo apt update && sudo apt upgrade; }
function pending { apt list --upgradable; }
function failed { systemctl --failed --no-pager; }
function service-log { [[ $# -gt 0 ]] || { echo 'Usage: service-log UNIT [ARGS]'; return 2; }; local unit=$1; shift; sudo journalctl -u "$unit" "$@"; }
function boot-errors { sudo journalctl -b -p warning --no-pager; }
function topmem { ps -eo pid,user,%mem,%cpu,comm --sort=-%mem | head -n 16; }
function topcpu { ps -eo pid,user,%cpu,%mem,comm --sort=-%cpu | head -n 16; }
function diskusage { df -hT -x tmpfs -x devtmpfs; printf '\nInodes:\n'; df -ih -x tmpfs -x devtmpfs; }
function bigfiles { du -x -h --max-depth=1 -- "${1:-.}" 2>/dev/null | sort -hr | head -n 20; }
function ports { sudo ss -tulpen; }
function netinfo { ip -br address; printf '\nRoutes:\n'; ip route; ip -6 route; }
function dnscheck { [[ $# -eq 1 ]] || { echo 'Usage: dnscheck NAME'; return 2; }; dig +short -q "$1" -t A; dig +short -q "$1" -t AAAA; }
function tlscheck { [[ $# -ge 1 && $# -le 2 ]] || { echo 'Usage: tlscheck HOST [PORT]'; return 2; }; timeout 12 openssl s_client -connect "$1:${2:-443}" -servername "$1" </dev/null 2>/dev/null | openssl x509 -noout -subject -issuer -dates; }
function mkcd { [[ $# -eq 1 ]] || { echo 'Usage: mkcd DIR'; return 2; }; mkdir -p -- "$1" && cd -- "$1"; }
function pathlist { tr ':' '\n' <<< "$PATH"; }
function docker-ps { sudo docker ps -a --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}'; }
function docker-logs { sudo docker compose logs -f --tail=100 "$@"; }
function docker-disk { sudo docker system df; }
function compose-check { sudo docker compose config --quiet; }

function health { python3 /usr/local/share/dotfiles/system-status.py "$@"; }
alias apt-history='python3 /usr/local/share/dotfiles/system-status.py --apt-history'
function apt-history-raw { sudo bash -c 'zcat -f /var/log/apt/history.log*' | less; }
function hfind {
    if [[ $# -eq 0 ]]; then echo 'Usage: hfind TEXT'; return 2; fi
    _dot_history_sync
    history | grep -iF -- "$*"
}
function hlast { _dot_history_sync; history "${1:-25}"; }
function hsearch {
    _dot_history_sync
    if command -v fzf >/dev/null; then
        # Print a matching command; never execute history automatically.
        history | fzf --tac --no-sort
    else
        printf 'Press Ctrl-R and type part of a command; Ctrl-R again finds older matches.\n'
    fi
}

# Print only once per interactive SSH shell. Not on noninteractive SSH/SCP/SFTP.
if [[ -n ${SSH_CONNECTION:-} && -t 1 && -z ${_DOT_HEALTH_SHOWN:-} && ! -e $HOME/.no-dotfiles-health ]]; then
    _DOT_HEALTH_SHOWN=1
    health
fi
