#!/usr/bin/env bash
set -Eeuo pipefail

# Remove Docker "ghost" containers: entries returned by `docker ps -a` whose
# IDs cannot be inspected by the same Docker daemon.
#
# Default: audit only
# Execute: sudo ./docker-remove-ghost-containers.sh --delete

MODE="audit"
if [[ "${1:-}" == "--delete" ]]; then
    MODE="delete"
elif [[ $# -gt 0 ]]; then
    echo "Usage: $0 [--delete]" >&2
    exit 2
fi

command -v docker >/dev/null 2>&1 || { echo "docker command not found" >&2; exit 1; }

mapfile -t listed_ids < <(docker container ls -aq --no-trunc)
ghost_ids=()

for id in "${listed_ids[@]}"; do
    [[ -n "$id" ]] || continue
    if ! docker container inspect "$id" >/dev/null 2>&1; then
        ghost_ids+=("$id")
    fi
done

if (( ${#ghost_ids[@]} == 0 )); then
    echo "No ghost containers found."
    exit 0
fi

echo "Ghost containers (${#ghost_ids[@]}):"
printf '  %s\n' "${ghost_ids[@]}"

if [[ "$MODE" != "delete" ]]; then
    echo
    echo "Audit only; no changes made. To clean them:"
    echo "  sudo $0 --delete"
    exit 0
fi

if (( EUID != 0 )); then
    echo "--delete must run as root (use sudo), because Docker services may need restarting." >&2
    exit 1
fi

if ! command -v systemctl >/dev/null 2>&1; then
    echo "Automatic cleanup supports systemd-based Linux only." >&2
    exit 1
fi

docker_root="$(docker info --format '{{.DockerRootDir}}')"
[[ -n "$docker_root" && "$docker_root" == /* && "$docker_root" != "/" ]] || {
    echo "Unsafe or empty DockerRootDir: $docker_root" >&2
    exit 1
}

echo "Restarting Docker to discard stale in-memory state..."
systemctl restart docker

remaining=()
for id in "${ghost_ids[@]}"; do
    if docker container ls -aq --no-trunc | grep -Fxq "$id" && \
       ! docker container inspect "$id" >/dev/null 2>&1; then
        remaining+=("$id")
    fi
done

if (( ${#remaining[@]} == 0 )); then
    echo "All ghost entries disappeared after restarting Docker."
    exit 0
fi

timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
quarantine="$docker_root/ghost-container-quarantine-$timestamp"
mkdir -m 0700 "$quarantine"

echo "Stopping Docker services and quarantining stale metadata..."
systemctl stop docker
systemctl stop containerd 2>/dev/null || true

moved=0
for id in "${remaining[@]}"; do
    source_dir="$docker_root/containers/$id"
    if [[ -d "$source_dir" ]]; then
        mv -- "$source_dir" "$quarantine/$id"
        echo "Quarantined: $source_dir"
        moved=$((moved + 1))
    else
        echo "No metadata directory found for: $id"
    fi
done

systemctl start containerd 2>/dev/null || true
systemctl start docker

still_visible=0
for id in "${remaining[@]}"; do
    if docker container ls -aq --no-trunc | grep -Fxq "$id"; then
        echo "Still visible after cleanup: $id" >&2
        still_visible=$((still_visible + 1))
    fi
done

echo "Quarantined $moved metadata directorie(s) at: $quarantine"
if (( still_visible > 0 )); then
    echo "$still_visible entry/entries remain; Docker's higher-level metadata may be corrupt." >&2
    exit 1
fi

echo "Ghost-container cleanup completed."
