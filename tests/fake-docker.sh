#!/usr/bin/env bash
#
# Minimal stand-in for the docker CLI, used by tests/test-backup.sh.
# Volumes are plain directories under $FAKE_DOCKER_ROOT/volumes/<name>.
# Only the subcommands used by the backup/restore scripts are implemented.

set -euo pipefail

ROOT="${FAKE_DOCKER_ROOT:?FAKE_DOCKER_ROOT not set}"
VOLS="${ROOT}/volumes"
mkdir -p "$VOLS"
echo "docker $*" >>"${ROOT}/calls.log"

cmd="${1:-}"
shift || true

case "$cmd" in
    info) exit 0 ;;
    volume)
        sub="$1"; shift
        case "$sub" in
            ls) find "$VOLS" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort ;;
            inspect) [[ -d "${VOLS}/$1" ]] ;;
            create) mkdir -p "${VOLS}/$1"; echo "$1" ;;
            *) echo "fake docker: unsupported volume $sub" >&2; exit 1 ;;
        esac ;;
    ps) [[ -n "${FAKE_RUNNING:-}" ]] && echo "${FAKE_RUNNING}"; exit 0 ;;
    pause|unpause) echo "$1" ;;
    run)
        # Translate "-v src:/dst[:ro]" mounts into a sed script over the command.
        sed_args=()
        while (($# > 0)); do
            case "$1" in
                --rm) shift ;;
                -v)
                    IFS=':' read -r src dst _ <<<"$2"
                    [[ "$src" == /* ]] || src="${VOLS}/${src}"
                    sed_args+=(-e "s#${dst}#${src}#g")
                    shift 2 ;;
                *) break ;;
            esac
        done
        shift  # image
        translated=()
        for arg in "$@"; do
            translated+=("$(printf '%s' "$arg" | sed "${sed_args[@]}")")
        done
        "${translated[@]}" ;;
    *) echo "fake docker: unsupported command $cmd" >&2; exit 1 ;;
esac
