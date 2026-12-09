#!/usr/bin/env bash
# Fetch the public repository into a temporary user-owned checkout.
set -euo pipefail
if [[ $EUID -eq 0 && -n ${SUDO_USER:-} ]]; then
    echo 'Run dotupdate as your normal user, without sudo.' >&2; exit 1
fi
repo=https://github.com/crawc/dotfiles.git
checkout=$(mktemp -d)
trap 'rm -rf -- "$checkout"' EXIT
printf 'Fetching %s\n' "$repo"
git clone --depth 1 -- "$repo" "$checkout/repo"
cd "$checkout/repo"
for file in install-baseline.sh bash-extras.sh system-status.py dotupdate.sh VERSION; do
    [[ -f $file ]] || { echo "Missing $file; publish the new baseline to the repository first." >&2; exit 1; }
done
printf '\nInstalled: '; cat /etc/dotfiles/version 2>/dev/null || printf 'legacy / unmanaged\n'
printf 'Available: '; cat VERSION
git log -1 --format='Commit: %h %s (%cs)'
printf '\nThe installer will run with elevated privileges. Review this repository before trusting it.\n'
printf 'Repository: %s\n' "$repo"
read -r -p 'Apply baseline upgrade now? [y/N] ' answer
case $answer in y|Y|yes|YES) ;; *) echo 'Cancelled.'; exit 0;; esac
bash ./install-baseline.sh --upgrade "$@"
