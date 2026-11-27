#!/usr/bin/env bash
#
# backup-volumes.sh - Back up Docker named volumes to compressed archives,
# with checksum verification and automatic rotation.
#
# By default it backs up every volume of the Compose project (label
# com.docker.compose.project=<project>). Each volume gets its own folder:
#
#   backups/
#     webstack_app-data/
#       webstack_app-data-20261127-030000.tar.gz
#       webstack_app-data-20261127-030000.tar.gz.sha256
#
# Designed to run from cron, e.g. every night at 03:00:
#   0 3 * * * /opt/webstack/scripts/backup-volumes.sh --dest /var/backups/webstack --keep 14 --pause
#
# License: MIT

set -Eeuo pipefail

readonly SCRIPT_NAME="${0##*/}"
readonly HELPER_IMAGE="alpine:3.22"
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
readonly TIMESTAMP

PROJECT="webstack"
DEST="./backups"
KEEP=7
VOLUMES=()
EXCLUDES=()
PAUSE="false"
DRY_RUN="false"
LOG_FILE=""
PAUSED_CONTAINERS=()

log() {
    local line
    line="$(date '+%Y-%m-%d %H:%M:%S') [$1] ${*:2}"
    printf '%s\n' "$line"
    if [[ -n "$LOG_FILE" && "$DRY_RUN" != "true" ]]; then
        printf '%s\n' "$line" >>"$LOG_FILE"
    fi
}
die() { log ERROR "$@" >&2; exit 1; }

usage() {
    cat <<EOF
Usage: ${SCRIPT_NAME} [options]

Back up Docker volumes to <dest>/<volume>/<volume>-<timestamp>.tar.gz and keep
only the newest N archives per volume.

Options:
  -p, --project NAME     Compose project whose volumes are backed up (default: ${PROJECT})
  -v, --volume NAME      Back up this volume (repeatable; overrides --project discovery)
  -x, --exclude NAME     Skip this volume (repeatable)
  -d, --dest DIR         Destination directory (default: ${DEST})
  -k, --keep N           Archives to keep per volume (default: ${KEEP})
      --pause            Pause containers using a volume while it is archived
                         (consistent snapshot, a few seconds of downtime)
  -l, --log-file PATH    Log file (default: <dest>/backup.log)
  -n, --dry-run          Show what would happen, change nothing
  -h, --help             Show this help

Examples:
  ${SCRIPT_NAME} --dest /var/backups/webstack --keep 14
  ${SCRIPT_NAME} -v webstack_app-data --pause --dry-run
EOF
}

parse_args() {
    while (($# > 0)); do
        case "$1" in
            -p|--project)  PROJECT="${2:?--project needs a value}"; shift ;;
            -v|--volume)   VOLUMES+=("${2:?--volume needs a value}"); shift ;;
            -x|--exclude)  EXCLUDES+=("${2:?--exclude needs a value}"); shift ;;
            -d|--dest)     DEST="${2:?--dest needs a value}"; shift ;;
            -k|--keep)     KEEP="${2:?--keep needs a value}"; shift ;;
            --pause)       PAUSE="true" ;;
            -l|--log-file) LOG_FILE="${2:?--log-file needs a value}"; shift ;;
            -n|--dry-run)  DRY_RUN="true" ;;
            -h|--help)     usage; exit 0 ;;
            *)             usage >&2; die "Unknown option: $1" ;;
        esac
        shift
    done
    [[ "$KEEP" =~ ^[1-9][0-9]*$ ]] || die "--keep must be a positive integer"
}

unpause_all() {
    local c
    for c in "${PAUSED_CONTAINERS[@]}"; do
        if docker unpause "$c" >/dev/null 2>&1; then
            log INFO "Unpaused container ${c:0:12}"
        else
            log WARN "Could not unpause container ${c:0:12}, check it manually"
        fi
    done
    PAUSED_CONTAINERS=()
    return 0
}
# Never leave containers frozen, whatever happens.
trap unpause_all EXIT
trap 'die "Interrupted"' INT TERM

discover_volumes() {
    if ((${#VOLUMES[@]} == 0)); then
        mapfile -t VOLUMES < <(docker volume ls -q --filter "label=com.docker.compose.project=${PROJECT}")
        ((${#VOLUMES[@]} > 0)) || die "No volumes found for Compose project '${PROJECT}'"
    fi
    local v x keep=()
    for v in "${VOLUMES[@]}"; do
        for x in "${EXCLUDES[@]}"; do
            [[ "$v" == "$x" || "$v" == "${PROJECT}_${x}" ]] && continue 2
        done
        docker volume inspect "$v" >/dev/null 2>&1 || die "Volume not found: $v"
        keep+=("$v")
    done
    VOLUMES=("${keep[@]}")
}

rotate() {
    local vol="$1" dir="$2" old
    local -a archives
    [[ -d "$dir" ]] || return 0
    # Timestamps sort lexically, newest first.
    mapfile -t archives < <(find "$dir" -maxdepth 1 -type f -name "${vol}-*.tar.gz" -printf '%f\n' | sort -r)
    if ((${#archives[@]} <= KEEP)); then
        return 0
    fi
    for old in "${archives[@]:KEEP}"; do
        if [[ "$DRY_RUN" == "true" ]]; then
            log DRY "would delete ${dir}/${old}"
        else
            rm -f -- "${dir}/${old}" "${dir}/${old}.sha256"
            log INFO "Rotated out ${old}"
        fi
    done
}

backup_volume() {
    local vol="$1" dir="${DEST}/${1}" archive="${1}-${TIMESTAMP}.tar.gz"
    local -a containers=()

    if [[ "$DRY_RUN" == "true" ]]; then
        log DRY "would archive volume ${vol} -> ${dir}/${archive}"
        rotate "$vol" "$dir"
        return 0
    fi

    mkdir -p "$dir"

    if [[ "$PAUSE" == "true" ]]; then
        mapfile -t containers < <(docker ps -q --filter "volume=${vol}" --filter "status=running")
        local c
        for c in "${containers[@]}"; do
            if docker pause "$c" >/dev/null; then
                PAUSED_CONTAINERS+=("$c")
                log INFO "Paused container ${c:0:12} (uses ${vol})"
            fi
        done
    fi

    local start=$SECONDS
    if ! docker run --rm \
            -v "${vol}:/source:ro" \
            -v "${dir}:/backup" \
            "$HELPER_IMAGE" \
            tar -czf "/backup/${archive}" -C /source . 2>>"${LOG_FILE}"; then
        unpause_all
        rm -f -- "${dir:?}/${archive}"
        log ERROR "Failed to archive ${vol}"
        return 1
    fi
    unpause_all

    # Verify the archive is readable before trusting it, then store its checksum.
    if ! gzip -t "${dir}/${archive}" 2>>"${LOG_FILE}"; then
        log ERROR "Archive integrity check failed: ${dir}/${archive}"
        return 1
    fi
    (cd "$dir" && sha256sum "$archive" >"${archive}.sha256")

    local size
    size="$(du -h "${dir}/${archive}" | cut -f1)"
    log OK "${vol} -> ${archive} (${size}, $((SECONDS - start))s)"
    rotate "$vol" "$dir"
}

main() {
    parse_args "$@"
    command -v docker >/dev/null || die "docker is not installed"
    docker info >/dev/null 2>&1 || die "Cannot talk to the Docker daemon (are you in the docker group?)"

    if [[ "$DRY_RUN" != "true" ]]; then
        mkdir -p "$DEST"
    fi
    # Docker bind mounts need an absolute path.
    if [[ -d "$DEST" ]]; then
        DEST="$(cd "$DEST" && pwd)"
    fi
    LOG_FILE="${LOG_FILE:-${DEST}/backup.log}"

    # Prevent two backups from running at the same time (e.g. slow run + cron).
    if [[ "$DRY_RUN" != "true" ]] && command -v flock >/dev/null; then
        exec 9>"${DEST}/.backup.lock"
        flock -n 9 || die "Another backup is already running"
    fi

    discover_volumes
    log INFO "Backing up ${#VOLUMES[@]} volume(s) to ${DEST} (keep ${KEEP}, pause: ${PAUSE})"

    local vol failed=0
    for vol in "${VOLUMES[@]}"; do
        backup_volume "$vol" || failed=$((failed + 1))
    done

    if ((failed > 0)); then
        die "${failed} volume(s) failed, see ${LOG_FILE}"
    fi
    log INFO "Done. Total backup size: $(du -sh "$DEST" 2>/dev/null | cut -f1 || echo n/a)"
}

main "$@"
