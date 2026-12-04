set positional-arguments

default:
    @just --list

# Compare locked Git revisions with the current source checkouts.
lock-check:
    bash scripts/elpaca-lock check

# Fetch missing locked commits without changing checkouts or builds.
lock-fetch:
    bash scripts/elpaca-lock fetch

# Apply changed Git pins and rebuild affected packages on next startup.
lock-apply:
    bash scripts/elpaca-lock apply

# Back up the entire installation for a clean reinstall on next startup.
lock-reset:
    bash scripts/elpaca-lock reset

# Fetch upstream changes, rebuild, and rewrite the lockfile.
packages-update:
    scripts/elpaca-update --lock-file "${EMACS_ELPACA_LOCK_FILE:-elpaca-lock.eld}"

# Record the current revisions without updating packages.
lock-write:
    scripts/elpaca-lock-write --lock-file "${EMACS_ELPACA_LOCK_FILE:-elpaca-lock.eld}"

# Create a portable source snapshot and its sidecars.
cache-create output:
    scripts/elpaca-cache-create --lock-file "${EMACS_ELPACA_LOCK_FILE:-elpaca-lock.eld}" --output "$1"

# Restore a snapshot without replacing existing sources or a differing lockfile.
cache-restore archive:
    bash scripts/elpaca-lock require-closed
    scripts/elpaca-cache-restore "$1"

# Replace existing sources, builds, and the repo's lockfile with a snapshot.
cache-restore-force archive:
    bash scripts/elpaca-lock require-closed
    scripts/elpaca-cache-restore --force "$1"
