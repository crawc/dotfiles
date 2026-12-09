# crawc/dotfiles

Personal Linux Bash configuration and a lightweight Ubuntu server baseline for consistent provisioning, troubleshooting and maintenance.

**Baseline version: 2.0.2** · Ubuntu with systemd · Bash · Python 3 (standard library only)

The baseline is additive: it preserves existing Bash prompts, legacy dotfiles, SSH/sudo configuration and Docker data. The original dotfiles installers are separate entry points; they do not automatically install the baseline.

## Quick start

On a new Ubuntu VM or an existing VM with the legacy dotfiles, run as your normal user:

```bash
git clone https://github.com/crawc/dotfiles.git ~/dotfiles-upgrade
cd ~/dotfiles-upgrade
bash ./install-baseline.sh --upgrade
```

If you already have that checkout, use:

```bash
cd ~/dotfiles-upgrade
git pull --ff-only
bash ./install-baseline.sh --upgrade
```

After successful installation, open a new SSH session or reload Bash:

```bash
exec bash
```

Verify the installation:

```bash
cat /etc/dotfiles/version
health
dothelp
maintenance
```

The installer is intended for Ubuntu systems with a running systemd instance (including Ubuntu 24.04 and 26.04 LTS). Other operating systems are not supported by this baseline. The installer installs packages and writes system configuration using sudo.

> **Important:** Automatic reboot checks are enabled by default. On production, cluster, or other availability-sensitive systems, use `--no-auto-reboot` and coordinate maintenance separately.

## Installation options

Run from the repository root:

| Command | Purpose |
| --- | --- |
| `bash ./install-baseline.sh` | Install the Ubuntu baseline |
| `bash ./install-baseline.sh --upgrade` | Install or reapply the baseline on an existing system |
| `bash ./install-baseline.sh --upgrade --docker` | Include optional Docker Engine and Compose setup |
| `bash ./install-baseline.sh --upgrade --no-auto-reboot` | Apply a persistent reboot hold |
| `bash ./install-baseline.sh --user chris` | Configure a specific existing user's Bash startup |
| `bash ./install-baseline.sh --no-shell` | Install system maintenance without editing a user's Bash startup |
| `bash ./install-baseline.sh --help` | Show available installer options |

Options may be combined. Existing reboot holds are preserved on upgrades. Run as the intended Bash user, or specify `--user` when provisioning as root.

## Future upgrades

Once installed, use:

```bash
dotupdate
```

The updater clones the public repository's default branch into a temporary directory, shows the installed version and available commit, asks for confirmation, and runs the baseline installer. Optional installer flags can be passed through, for example `dotupdate --no-auto-reboot`.

Only approve changes from a trusted repository: the fetched installer runs with elevated privileges. The updater does not verify signed releases or replace legacy dotfiles. The installed version and commit are recorded in `/etc/dotfiles/version` near the end of installation.

## System status dashboard

The btop-inspired status screen appears during interactive SSH sessions and can be displayed manually:

```bash
health
```

Features:

- Hostname header: `HOSTNAME - | SYSTEM STATUS`.
- Adaptive panels with ANSI colors, Unicode borders and resource meters.
- OS, kernel, uptime, last reboot, network addresses and load.
- Memory, filesystem, swap and inode usage.
- Service health, time synchronization, Docker and reboot state.
- Last APT activity, last upgrade, package counts and recent transaction history.
- Upcoming maintenance timers and warnings when scheduled times differ from the target windows.

The dashboard is read-only, runs without sudo, and makes no external network requests. APT statistics cover retained, readable APT history logs, including compressed rotations; counts represent package operations, not unique packages or a complete audit. Direct dpkg changes may not appear.

### Standalone demo (no installation)

From the repository directory, with Python 3 installed:

```bash
python3 system-status.py --demo
python3 system-status.py --demo --width 120
python3 system-status.py --demo --width 200
```

Demo mode also works on macOS and uses simulated data. For actual Linux system information:

```bash
python3 system-status.py
```

Use `--no-color` or `--ascii` for terminals with limited rendering support.

To hide or restore the automatic SSH dashboard for your user:

```bash
touch ~/.no-dotfiles-health
# Restore the dashboard on future SSH logins:
rm -f ~/.no-dotfiles-health
```

## Automatic maintenance

| Task | Daily target window | Random delay |
| --- | --- | --- |
| Refresh package lists and download updates | 10 PM–midnight (22:00–00:00) | Up to 2 hours |
| Install updates | Midnight–2 AM (00:00–02:00) | Up to 2 hours |
| Reboot check | 2–5 AM (02:00–05:00) | Up to 3 hours |

The independent systemd timers randomize their delays on each firing and use the host's local timezone. The baseline enables regular Ubuntu and security updates, removes obsolete kernels and newly unused dependencies, and configures weekly APT cache cleaning. Existing APT origin permissions are preserved; third-party origins are not explicitly added by the baseline. Major OS release upgrades are not automated.

The reboot checker requires `/run/reboot-required` and checks the time window, administrator hold, container state, APT activity and shutdown inhibitors. These checks are best-effort and not atomic. A missed or blocked reboot check waits for a subsequent scheduled run. Timers are not intended to catch up missed runs; updates may run beyond their start window and downloads may also occur during installation. Random delays do not guarantee non-overlap or cluster availability.

### Control and inspect maintenance

```bash
maintenance
reboot-status
reboot-disable
reboot-enable
```

`reboot-disable` creates `/etc/dotfiles/no-auto-reboot`; `reboot-enable` removes it. Removing a hold does not start a disabled timer. Automatic reboot timers are disabled in containers.

To verify effective settings:

```bash
systemctl list-timers --all apt-daily.timer apt-daily-upgrade.timer dotfiles-reboot.timer
apt-config dump | grep -E 'Allowed-Origins|Origins-Pattern|APT::Periodic|Automatic-Reboot'
sudo unattended-upgrade --dry-run --debug
```

The legacy `srr` command is not managed by the baseline; review it before using it alongside automatic reboots.

## Command reference

Run `dothelp` for the installed command reference. The following are baseline additions, not an inventory of the original aliases.

| Command | Description |
| --- | --- |
| `health` | System status dashboard |
| `dothelp` | Show available baseline commands |
| `dotupdate` | Fetch and apply the latest baseline |
| `maintenance` | Show upcoming maintenance timers |
| `apt-history [N]` | Recent APT transactions and package counts (default 20) |
| `apt-history-raw` | Raw current and rotated APT logs (sudo) |
| `update-log` | Follow unattended-upgrades logs |
| `reboot-log` | Show automatic reboot-check logs |
| `reboot-status` | Show reboot requirement, hold and schedule |
| `reboot-disable` / `reboot-enable` | Set or remove the persistent reboot hold |
| `sysupdate` | Interactively refresh and upgrade packages |
| `pending` | List upgrades from cached APT metadata |
| `failed` | Show failed systemd units |
| `service-log UNIT [ARGS]` | Read service journal |
| `boot-errors` | Warnings and errors from the current boot |
| `topcpu` / `topmem` | Top CPU or memory consuming processes |
| `diskusage` | Disk space and inode utilization |
| `bigfiles [DIR]` | Largest entries on the same filesystem |
| `ports` | Listening network sockets (sudo) |
| `netinfo` | Interface addresses and routes |
| `dnscheck NAME` | DNS A and AAAA lookups |
| `tlscheck HOST [PORT]` | TLS certificate subject, issuer and validity dates |
| `docker-ps` | Docker container overview |
| `docker-logs SERVICE [ARGS]` | Follow Compose service logs |
| `docker-disk` | Docker storage usage |
| `compose-check` | Validate current Compose configuration |
| `mkcd DIR` | Create and enter a directory |
| `pathlist` | Show PATH entries |
| `hfind TEXT` | Case-insensitive literal history search |
| `hlast [N]` | Show recent commands (default 25) |
| `hsearch` | Reverse history search guidance or fzf picker if installed |

## Bash history

The baseline retains 20,000 history entries in memory and 50,000 on disk, enables timestamped history, appends rather than overwrites, reduces duplicates, and reads history between interactive prompts to help synchronize concurrent SSH sessions.

```bash
hfind docker
hfind "apt install"
hlast 50
hsearch
```

Use **Ctrl+R** for interactive reverse history search, repeat Ctrl+R for older matches, and Ctrl+G to cancel. Search helpers do not automatically execute matches. A leading space suppresses history recording with the configured `HISTCONTROL`; avoid putting secrets in command lines regardless.

## Core packages

The baseline keeps its default package set small:

- `nano`, `htop`, `tmux`, `bash-completion`
- `curl`, `wget`, `git`, `jq`, `python3`
- `net-tools`, `dnsutils`, `iputils-ping`, `traceroute`, `lsof`
- `tree`, `rsync`, `zip`, `unzip`
- `unattended-upgrades`, `ca-certificates`, `psmisc`

Unavailable optional packages are skipped. Existing packages are not removed simply because they are absent from this list.

## Optional Docker and Compose

Use `--docker` to install Docker on a new Docker host using Docker's official APT repository:

- `docker-ce`, `docker-ce-cli`, `containerd.io`
- `docker-buildx-plugin`, `docker-compose-plugin`

Use `docker compose`, not the legacy standalone `docker-compose` command. Existing Docker/container runtimes or existing Docker repository configurations are detected and left for manual review; no automatic migration, data deletion or Docker-group membership changes occur. Running container images and volumes are not automatically updated or pruned.

## Managed files and troubleshooting

| Location | Purpose |
| --- | --- |
| `/etc/dotfiles/version` | Installed baseline version and commit |
| `/etc/dotfiles/no-auto-reboot` | Persistent reboot hold (when present) |
| `/etc/dotfiles/backup.*` | Root-owned backups of replaced managed configuration |
| `/etc/apt/apt.conf.d/zz-dotfiles-periodic` | Automatic update settings |
| `/etc/apt/apt.conf.d/zz-dotfiles-maintenance` | Allowed origins and cleanup settings |
| `/etc/systemd/system/apt-daily.timer.d/90-dotfiles.conf` | Download schedule |
| `/etc/systemd/system/apt-daily-upgrade.timer.d/90-dotfiles.conf` | Installation schedule |
| `/etc/systemd/system/dotfiles-reboot.{service,timer}` | Conditional reboot units |
| `/usr/local/sbin/dotfiles-auto-reboot` | Reboot checker |
| `/usr/local/share/dotfiles/system-status.py` | Status and APT history utility |
| `/usr/local/share/dotfiles/bash-extras.sh` | Bash helpers and history configuration |
| `/usr/local/bin/dotupdate` | GitHub update utility |
| `~/.bashrc.dotfiles-backup.*` | User's Bash configuration backups |

If `health` or `dothelp` is missing, first check:

```bash
cat /etc/dotfiles/version
ls -l /usr/local/share/dotfiles/
grep -n bash-extras ~/.bashrc
```

If the installed files exist, open a new SSH session or run `source ~/.bashrc`. If files or version are missing, update the checkout and retry with logging:

```bash
cd ~/dotfiles-upgrade
git pull --ff-only
sudo bash -x ./install-baseline.sh --upgrade --user "$(whoami)" 2>&1 | tee /tmp/dotfiles-upgrade.log
result=${PIPESTATUS[0]}
printf 'Installer exit code: %s\n' "$result"
```

Version 2.0.2 fixes the exit-141 (SIGPIPE) package detection failure in 2.0.1. A failed installation may have applied some settings already. The installer can be reapplied but is not transactional and does not offer a full rollback. To recover configuration, inspect the backups, restore only intended files, run `sudo systemctl daemon-reload`, and restart the relevant timers. Newly created files may need manual removal.

## Release notes

| Version | Changes |
| --- | --- |
| 2.0.2 | Fix package detection pipeline SIGPIPE under `pipefail` |
| 2.0.1 | btop-inspired responsive dashboard |
| 2.0.0 | Randomized maintenance, APT history, lean package baseline, Bash history and GitHub updater |

## Repository layout

The baseline adds `install-baseline.sh`, `bash-extras.sh`, `system-status.py`, `dotupdate.sh` and `VERSION` to the existing repository. The original installers and legacy Bash files remain separate. Run the baseline explicitly after legacy provisioning; avoid running two Docker installation routines.

---

## Original dotfiles documentation

# Installation
### Change folder, download, and install.
```
cd ~ && git clone https://github.com/crawc/dotfiles.git && cd dotfiles && ./install.sh
```


# Uninstallation

### Change to dotfiles folder
```
cd ~/dotfiles
```

### Run uninstaller
```
./uninstall.sh
```

### Update just the bashrc file
```
wget https://raw.githubusercontent.com/crawc/dotfiles/master/.bashrc -O ~/.bashrc
```
or bash_aliases
```
wget https://github.com/crawc/dotfiles/blob/master/.bash_aliases -O ~/.bash_aliases
```
