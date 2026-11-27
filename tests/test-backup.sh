#!/usr/bin/env bash
#
# End-to-end test of backup-volumes.sh and restore-volume.sh against a fake
# docker CLI (no Docker daemon needed). Run: ./tests/test-backup.sh

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="${HERE}/../scripts"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

export FAKE_DOCKER_ROOT="${WORK}/docker"
mkdir -p "${WORK}/bin" "${FAKE_DOCKER_ROOT}/volumes"
cp "${HERE}/fake-docker.sh" "${WORK}/bin/docker"
chmod +x "${WORK}/bin/docker"
export PATH="${WORK}/bin:${PATH}"

PASS=0
FAIL=0
check() {
    local desc="$1"; shift
    if "$@"; then
        printf '  \e[32mPASS\e[0m %s\n' "$desc"; PASS=$((PASS + 1))
    else
        printf '  \e[31mFAIL\e[0m %s\n' "$desc"; FAIL=$((FAIL + 1))
    fi
}
count() { find "$1" -maxdepth 1 -name "$2" 2>/dev/null | wc -l; }

# Two fake volumes with some data
mkdir -p "${FAKE_DOCKER_ROOT}/volumes/webstack_app-data/sub" "${FAKE_DOCKER_ROOT}/volumes/webstack_certs"
echo "hello" >"${FAKE_DOCKER_ROOT}/volumes/webstack_app-data/app.db"
echo "nested" >"${FAKE_DOCKER_ROOT}/volumes/webstack_app-data/sub/file.txt"
echo "cert" >"${FAKE_DOCKER_ROOT}/volumes/webstack_certs/cert.pem"

DEST="${WORK}/backups"

echo "dry-run"
"${SCRIPTS}/backup-volumes.sh" --dest "$DEST" --dry-run >/dev/null
check "dry-run creates nothing" test ! -e "$DEST"

echo "backup + rotation"
for _ in 1 2 3; do
    "${SCRIPTS}/backup-volumes.sh" --dest "$DEST" --keep 2 >/dev/null
    sleep 1.1   # archives are timestamped to the second
done
check "keeps 2 archives for app-data" test "$(count "${DEST}/webstack_app-data" '*.tar.gz')" -eq 2
check "keeps 2 archives for certs" test "$(count "${DEST}/webstack_certs" '*.tar.gz')" -eq 2
check "one checksum per archive" test "$(count "${DEST}/webstack_app-data" '*.sha256')" -eq 2
check "checksums verify" bash -c "cd '${DEST}/webstack_app-data' && sha256sum --quiet -c ./*.sha256"
check "log file written" test -s "${DEST}/backup.log"

echo "exclude + pause"
: >"${FAKE_DOCKER_ROOT}/calls.log"
FAKE_RUNNING=abc123 "${SCRIPTS}/backup-volumes.sh" --dest "$DEST" --keep 2 -x certs --pause >/dev/null
check "excluded volume not archived" bash -c "! grep -q 'webstack_certs:/source' '${FAKE_DOCKER_ROOT}/calls.log'"
check "container paused" grep -q "docker pause abc123" "${FAKE_DOCKER_ROOT}/calls.log"
check "container unpaused" grep -q "docker unpause abc123" "${FAKE_DOCKER_ROOT}/calls.log"

echo "restore"
latest="$(find "${DEST}/webstack_app-data" -name '*.tar.gz' | sort | tail -n1)"
echo "corrupted" >"${FAKE_DOCKER_ROOT}/volumes/webstack_app-data/app.db"
"${SCRIPTS}/restore-volume.sh" --yes "$latest" webstack_app-data >/dev/null
check "data restored" grep -qx "hello" "${FAKE_DOCKER_ROOT}/volumes/webstack_app-data/app.db"
check "nested data restored" test -f "${FAKE_DOCKER_ROOT}/volumes/webstack_app-data/sub/file.txt"

echo "restore refuses corrupted archive"
echo "garbage" >>"$latest"
check "checksum mismatch detected" bash -c "! '${SCRIPTS}/restore-volume.sh' --yes '$latest' webstack_app-data >/dev/null 2>&1"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
