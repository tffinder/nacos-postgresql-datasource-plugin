#!/usr/bin/env bash
# Fast launcher contract tests. No Java, database, downloads, or Docker required.
set -euo pipefail
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
TEST_DIR=$(mktemp -d)
trap 'rm -rf -- "$TEST_DIR"' EXIT
BUNDLE="$TEST_DIR/nacos"
mkdir -p "$BUNDLE/bin" "$BUNDLE/jre/bin" "$BUNDLE/conf" "$TEST_DIR/tools"
cp "$SCRIPT_DIR/start-pg.sh" "$BUNDLE/bin/start-pg.sh"
printf 'amd64\n' > "$BUNDLE/ARCHITECTURE"
cat > "$BUNDLE/jre/bin/java" <<'JAVA'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$CAPTURE_FILE"
exit "${FAKE_JAVA_EXIT:-0}"
JAVA
cat > "$TEST_DIR/tools/uname" <<'UNAME'
#!/usr/bin/env bash
case "${1:-}" in
  -s) echo Linux ;;
  -m) echo "${FAKE_HOST_ARCH:-x86_64}" ;;
  *) exit 2 ;;
esac
UNAME
chmod +x "$BUNDLE/jre/bin/java" "$TEST_DIR/tools/uname"
export PATH="$TEST_DIR/tools:$PATH"
export CAPTURE_FILE="$TEST_DIR/java-args.txt"
unset NACOS_DB_URL NACOS_DB_USER NACOS_DB_PASSWORD NACOS_MODE NACOS_SERVERS \
  NACOS_AUTH_ENABLE NACOS_AUTH_TOKEN NACOS_AUTH_IDENTITY_KEY NACOS_AUTH_IDENTITY_VALUE \
  NACOS_JAVA_OPTS JAVA_TOOL_OPTIONS _JAVA_OPTIONS JDK_JAVA_OPTIONS
expect_failure() {
  local needle=$1
  shift
  if "$@" > "$TEST_DIR/output.txt" 2>&1; then
    echo "Expected launcher failure: $needle" >&2
    exit 1
  fi
  [[ "$(<"$TEST_DIR/output.txt")" == *"$needle"* ]] || {
    echo "Missing expected failure diagnostic: $needle" >&2
    exit 1
  }
}
expect_failure 'Set NACOS_DB_URL' bash "$BUNDLE/bin/start-pg.sh"
export NACOS_DB_URL=jdbc:postgresql://db:5432/nacos
export NACOS_DB_USER=nacos
expect_failure 'Set NACOS_DB_PASSWORD' bash "$BUNDLE/bin/start-pg.sh"
export NACOS_DB_PASSWORD='password with $ and = ; characters'
bash "$BUNDLE/bin/start-pg.sh" --server.port=8850 > "$TEST_DIR/output.txt" 2>&1
ARGS=$(<"$CAPTURE_FILE")
[[ "$ARGS" == *'-Dnacos.standalone=true'* ]]
[[ "$ARGS" == *"--spring.config.additional-location=file:${BUNDLE}/conf/,file:${BUNDLE}/conf/postgresql.properties"* ]]
[[ "$ARGS" == *'--server.port=8850'* ]]
[[ "$ARGS" != *"$NACOS_DB_PASSWORD"* ]]
[[ "$(<"$TEST_DIR/output.txt")" != *"$NACOS_DB_PASSWORD"* ]]
[[ -d "$BUNDLE/logs" && -d "$BUNDLE/data" ]]
export NACOS_MODE=cluster
expect_failure 'Cluster mode requires' bash "$BUNDLE/bin/start-pg.sh"
export NACOS_SERVERS=nacos-1:8848,nacos-2:8848
bash "$BUNDLE/bin/start-pg.sh" > "$TEST_DIR/output.txt" 2>&1
ARGS=$(<"$CAPTURE_FILE")
[[ "$ARGS" == *'-Dnacos.standalone=false'* ]]
[[ "$ARGS" == *'-Dnacos.member.list=nacos-1:8848,nacos-2:8848'* ]]
export NACOS_AUTH_ENABLE=true NACOS_AUTH_TOKEN=do-not-echo-this-token
bash "$BUNDLE/bin/start-pg.sh" > "$TEST_DIR/output.txt" 2>&1
ARGS=$(<"$CAPTURE_FILE")
[[ "$ARGS" == *'-Dnacos.core.auth.enabled=true'* ]]
[[ "$ARGS" == *'-Dnacos.core.auth.plugin.nacos.token.secret.key=${NACOS_AUTH_TOKEN}'* ]]
[[ "$ARGS" != *"$NACOS_AUTH_TOKEN"* ]]
export FAKE_HOST_ARCH=aarch64
expect_failure 'CPU mismatch' bash "$BUNDLE/bin/start-pg.sh"
unset FAKE_HOST_ARCH
export NACOS_MODE=invalid
expect_failure 'NACOS_MODE must be' bash "$BUNDLE/bin/start-pg.sh"
export NACOS_MODE=standalone NACOS_DB_PASSWORD='' FAKE_JAVA_EXIT=37
status=0
bash "$BUNDLE/bin/start-pg.sh" > "$TEST_DIR/output.txt" 2>&1 || status=$?
[[ "$status" == 37 ]] || { echo 'Launcher did not propagate Java exit status.' >&2; exit 1; }
echo 'PASS: launcher validation, datasource secrecy, standalone/cluster modes, auth placeholder, CPU guard, argument forwarding, and exit status.'
