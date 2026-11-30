#!/usr/bin/env bash
# Run the same real Nacos/PostgreSQL HTTP suite on a binary archive or Docker image.
set -euo pipefail
if [ "$#" -ne 4 ]; then
    printf 'Usage: %s binary|image ARCHIVE_OR_TAG amd64|arm64 TEST_ID\n' "$0" >&2
    exit 2
fi
KIND="$1"; ARTIFACT="$2"; ARCH="$3"; TEST_ID="$4"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
case "$KIND" in binary|image) ;; *) exit 2 ;; esac
case "$ARCH" in amd64|arm64) ;; *) exit 2 ;; esac
case "$(uname -m)/$ARCH" in x86_64/amd64|aarch64/arm64) ;; *) printf 'Native runner architecture mismatch\n' >&2; exit 1 ;; esac
: "${NACOS_DB_URL:?Set NACOS_DB_URL}"
: "${NACOS_DB_USER:?Set NACOS_DB_USER}"
: "${NACOS_DB_PASSWORD:?Set NACOS_DB_PASSWORD}"
RUN_ROOT="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/nacos-distribution.XXXXXX")"
PID=""; CONTAINER=""; HOME_DIR=""
cleanup() {
    local result=$?
    trap - EXIT
    if [ -n "$CONTAINER" ]; then
        docker logs "$CONTAINER" > "$RUN_ROOT/container.out" 2>&1 || true
        docker stop --time 30 "$CONTAINER" >/dev/null 2>&1 || true
        docker rm "$CONTAINER" >/dev/null 2>&1 || true
    fi
    if [ -n "$PID" ]; then
        kill "$PID" 2>/dev/null || true
        wait "$PID" 2>/dev/null || true
    fi
    if [ "$result" -ne 0 ]; then
        printf 'Verification failed; diagnostic logs kept at %s\n' "$RUN_ROOT" >&2
    else
        rm -rf -- "$RUN_ROOT"
    fi
    exit "$result"
}
trap cleanup EXIT
if [ "$KIND" = binary ]; then
    test -s "$ARTIFACT"
    tar -xzf "$ARTIFACT" -C "$RUN_ROOT"
    HOME_DIR="$RUN_ROOT/nacos"
    test -x "$HOME_DIR/jre/bin/java"
    test -s "$HOME_DIR/bin/start-pg.sh"
    (cd "$HOME_DIR" && sha256sum --check --strict SHA256SUMS >/dev/null)
    jq -e --arg arch "$ARCH" '.architecture == $arch and .nacosVersion == "2.5.5" and .pluginVersion == "2.5.5.2"' "$HOME_DIR/BUNDLE-METADATA.json" >/dev/null
    case "$ARCH" in amd64) EXPECTED_MACHINE=62 ;; arm64) EXPECTED_MACHINE=183 ;; esac
    # ELF e_machine proves the runtime's ISA before executing it natively.
    ACTUAL_MACHINE="$(od -An -tu2 -j18 -N2 "$HOME_DIR/jre/bin/java" | tr -d '[:space:]')"
    [ "$ACTUAL_MACHINE" = "$EXPECTED_MACHINE" ] || { printf 'Wrong ELF architecture\n' >&2; exit 1; }
    "$HOME_DIR/jre/bin/java" -version
    if [ -n "${EXPECTED_PLUGIN_JAR:-}" ]; then
        cmp "$EXPECTED_PLUGIN_JAR" "$HOME_DIR/plugins/$(basename -- "$EXPECTED_PLUGIN_JAR")"
    fi
    if [ -n "${EXPECTED_SCHEMA:-}" ]; then cmp "$EXPECTED_SCHEMA" "$HOME_DIR/conf/nacos-pg.sql"; fi
    NACOS_MODE=standalone bash "$HOME_DIR/bin/start-pg.sh" > "$RUN_ROOT/launcher.out" 2>&1 &
    PID=$!
    LOG_DIR="$HOME_DIR/logs"
else
    if [ -f "$ARTIFACT" ]; then docker load --input "$ARTIFACT"; fi
    IMAGE_TAG="${VERIFY_IMAGE_TAG:-nacos-postgresql:2.5.5.2-$ARCH}"
    if [ ! -f "$ARTIFACT" ]; then IMAGE_TAG="$ARTIFACT"; fi
    [ "$(docker image inspect --format '{{.Architecture}}' "$IMAGE_TAG")" = "$ARCH" ]
    CONTAINER="nacos-pg-$ARCH-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
    LOG_DIR="$RUN_ROOT/logs"
    mkdir -p "$LOG_DIR"
    chmod 0777 "$LOG_DIR"
    docker run --detach --name "$CONTAINER" --network host \
        --env NACOS_MODE=standalone --env NACOS_DB_URL --env NACOS_DB_USER --env NACOS_DB_PASSWORD \
        --mount "type=bind,src=$LOG_DIR,dst=/opt/nacos/logs" "$IMAGE_TAG" >/dev/null
    if [ -n "${EXPECTED_PLUGIN_JAR:-}" ]; then
        docker cp "$CONTAINER:/opt/nacos/plugins/$(basename -- "$EXPECTED_PLUGIN_JAR")" "$RUN_ROOT/plugin.jar"
        cmp "$EXPECTED_PLUGIN_JAR" "$RUN_ROOT/plugin.jar"
    fi
    if [ -n "${EXPECTED_SCHEMA:-}" ]; then
        docker cp "$CONTAINER:/opt/nacos/conf/nacos-pg.sql" "$RUN_ROOT/schema.sql"
        cmp "$EXPECTED_SCHEMA" "$RUN_ROOT/schema.sql"
    fi
fi
NACOS_LOG_DIR="$LOG_DIR" VERIFY_TEST_ID="$TEST_ID" bash "$SCRIPT_DIR/verify-nacos.sh"
if [ -n "$PID" ]; then kill -0 "$PID"; fi
if [ -n "$CONTAINER" ]; then
    [ "$(docker inspect --format '{{.State.Running}}' "$CONTAINER")" = true ]
fi
printf '[PASS] %s distribution on native linux/%s completed the full suite.\n' "$KIND" "$ARCH"
