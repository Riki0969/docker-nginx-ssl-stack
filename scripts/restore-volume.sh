#!/usr/bin/env bash
#
# restore-volume.sh - Restore a Docker volume from an archive created by
# backup-volumes.sh. Verifies the SHA-256 checksum when available.
#
#   docker compose stop app
#   ./scripts/restore-volume.sh backups/webstack_app-data/webstack_app-data-20261127-030000.tar.gz webstack_app-data
#   docker compose start app
#
# License: MIT

set -Eeuo pipefail

readonly SCRIPT_NAME="${0##*/}"
readonly HELPER_IMAGE="alpine:3.22"

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<EOF
Usage: ${SCRIPT_NAME} [--yes] ARCHIVE VOLUME

Replaces the whole content of VOLUME with ARCHIVE.
Stop the containers using the volume first (docker compose stop <service>).

  -y, --yes    Do not ask for confirmation
  -h, --help   Show this help
EOF
}

ASSUME_YES="false"
ARGS=()
while (($# > 0)); do
    case "$1" in
        -y|--yes)  ASSUME_YES="true" ;;
        -h|--help) usage; exit 0 ;;
        -*)        usage >&2; die "Unknown option: $1" ;;
        *)         ARGS+=("$1") ;;
    esac
    shift
done
((${#ARGS[@]} == 2)) || { usage >&2; exit 1; }

ARCHIVE="${ARGS[0]}"
VOLUME="${ARGS[1]}"

[[ -f "$ARCHIVE" ]] || die "Archive not found: $ARCHIVE"
ARCHIVE_DIR="$(cd "$(dirname "$ARCHIVE")" && pwd)"
ARCHIVE_NAME="$(basename "$ARCHIVE")"

if [[ -f "${ARCHIVE_DIR}/${ARCHIVE_NAME}.sha256" ]]; then
    (cd "$ARCHIVE_DIR" && sha256sum --quiet -c "${ARCHIVE_NAME}.sha256") \
        || die "Checksum mismatch, refusing to restore a corrupted archive"
    echo "Checksum OK"
else
    echo "WARNING: no .sha256 file next to the archive, skipping checksum verification"
fi
gzip -t "$ARCHIVE" || die "Archive is not a valid gzip file"

running="$(docker ps -q --filter "volume=${VOLUME}")"
if [[ -n "$running" ]]; then
    die "Containers are still using ${VOLUME}: $(echo "$running" | tr '\n' ' ')- stop them first"
fi

if ! docker volume inspect "$VOLUME" >/dev/null 2>&1; then
    echo "Volume ${VOLUME} does not exist, creating it"
    docker volume create "$VOLUME" >/dev/null
fi

if [[ "$ASSUME_YES" != "true" ]]; then
    read -r -p "This will ERASE all data in volume '${VOLUME}'. Continue? [y/N] " reply
    [[ "$reply" =~ ^[Yy]$ ]] || die "Aborted"
fi

docker run --rm \
    -v "${VOLUME}:/target" \
    -v "${ARCHIVE_DIR}:/backup:ro" \
    "$HELPER_IMAGE" \
    sh -c "find /target -mindepth 1 -delete && tar -xzf '/backup/${ARCHIVE_NAME}' -C /target"

echo "Restored ${ARCHIVE_NAME} into volume ${VOLUME}"
