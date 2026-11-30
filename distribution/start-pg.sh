#!/usr/bin/env bash
# Foreground launcher shared by the Linux binary distribution and the image.
set -euo pipefail
fail() { echo "ERROR: $*" >&2; exit 1; }
NACOS_HOME=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
export NACOS_HOME
export JAVA_HOME="$NACOS_HOME/jre"
export PATH="$JAVA_HOME/bin:$PATH"
NACOS_MODE=${NACOS_MODE:-standalone}
NACOS_JAVA_OPTS=${NACOS_JAVA_OPTS:--Xms512m -Xmx512m}
[[ -n ${NACOS_DB_URL:-} ]] || fail 'Set NACOS_DB_URL, for example jdbc:postgresql://db:5432/nacos.'
[[ "$NACOS_DB_URL" == jdbc:postgresql://* ]] || fail 'NACOS_DB_URL must use jdbc:postgresql://.'
[[ -n ${NACOS_DB_USER:-} ]] || fail 'Set NACOS_DB_USER.'
[[ ${NACOS_DB_PASSWORD+x} ]] || fail 'Set NACOS_DB_PASSWORD (an explicitly empty value is allowed).'
[[ -x "$JAVA_HOME/bin/java" ]] || fail "Bundled Java executable not found: $JAVA_HOME/bin/java"
# Keep credentials in the environment; Spring resolves them from the properties
# file. Do not write their values to disk or echo the Java command line.
export NACOS_DB_URL NACOS_DB_USER NACOS_DB_PASSWORD
mode_options=()
case "$NACOS_MODE" in
  standalone) mode_options+=('-Dnacos.standalone=true') ;;
  cluster)
    mode_options+=('-Dnacos.standalone=false')
    if [[ -n ${NACOS_SERVERS:-} ]]; then
      mode_options+=("-Dnacos.member.list=${NACOS_SERVERS}")
    elif [[ ! -s "$NACOS_HOME/conf/cluster.conf" ]]; then
      fail 'Cluster mode requires NACOS_SERVERS (comma-separated host:port members) or conf/cluster.conf.'
    fi
    ;;
  *) fail 'NACOS_MODE must be standalone or cluster.' ;;
esac
if [[ -f "$NACOS_HOME/ARCHITECTURE" ]]; then
  read -r bundle_arch < "$NACOS_HOME/ARCHITECTURE"
  case "$(uname -m)" in
    x86_64|amd64) host_arch=amd64 ;;
    aarch64|arm64) host_arch=arm64 ;;
    *) fail 'This bundle requires a Linux amd64 or arm64 host.' ;;
  esac
  [[ "$host_arch" == "$bundle_arch" ]] || fail "CPU mismatch: bundle=$bundle_arch, host=$host_arch"
fi
[[ "$(uname -s)" == Linux ]] || fail 'This distribution requires Linux with glibc.'
mkdir -p "$NACOS_HOME/logs" "$NACOS_HOME/data"
# Simple whitespace-separated JVM switches; there is intentionally no eval.
# Use JAVA_TOOL_OPTIONS if the JVM option itself needs embedded whitespace.
read -r -a java_options <<< "$NACOS_JAVA_OPTS"
[[ ! ${NACOS_AUTH_ENABLE+x} ]] || mode_options+=("-Dnacos.core.auth.enabled=${NACOS_AUTH_ENABLE}")
[[ ! ${NACOS_AUTH_IDENTITY_KEY+x} ]] || mode_options+=("-Dnacos.core.auth.server.identity.key=${NACOS_AUTH_IDENTITY_KEY}")
[[ ! ${NACOS_AUTH_IDENTITY_VALUE+x} ]] || mode_options+=("-Dnacos.core.auth.server.identity.value=${NACOS_AUTH_IDENTITY_VALUE}")
# Auth token stays in the environment via the optional placeholder below.
if [[ ${NACOS_AUTH_TOKEN+x} ]]; then
  mode_options+=('-Dnacos.core.auth.plugin.nacos.token.secret.key=${NACOS_AUTH_TOKEN}')
fi
cd -- "$NACOS_HOME"
echo "Starting Nacos with PostgreSQL (${NACOS_MODE}); logs: ${NACOS_HOME}/logs" >&2
exec "$JAVA_HOME/bin/java" "${java_options[@]}" "${mode_options[@]}" \
  "-Dloader.path=${NACOS_HOME}/plugins,${NACOS_HOME}/plugins/health,${NACOS_HOME}/plugins/cmdb,${NACOS_HOME}/plugins/selector" \
  "-Dnacos.home=${NACOS_HOME}" \
  -jar "$NACOS_HOME/target/nacos-server.jar" \
  "--spring.config.additional-location=file:${NACOS_HOME}/conf/,file:${NACOS_HOME}/conf/postgresql.properties" \
  "--logging.config=${NACOS_HOME}/conf/nacos-logback.xml" \
  --server.max-http-header-size=524288 \
  "$@"
