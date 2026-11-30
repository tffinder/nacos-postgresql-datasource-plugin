#!/usr/bin/env bash
# Build an architecture-specific Nacos + PostgreSQL plugin + Temurin JRE bundle.
set -euo pipefail
umask 022

usage() {
  echo "Usage: $0 amd64|arm64 PLUGIN_JAR SCHEMA_SQL OUTPUT_DIR" >&2
  exit 2
}
fail() { echo "ERROR: $*" >&2; exit 1; }
[[ $# == 4 ]] || usage
ARCH=$1
case "$ARCH" in
  amd64) TEMURIN_ARCH=x64 ;;
  arm64) TEMURIN_ARCH=aarch64 ;;
  *) usage ;;
esac
PLUGIN_JAR=$2
SCHEMA_SQL=$3
OUTPUT_DIR=$4
NACOS_VERSION=${NACOS_VERSION:-2.5.5}
PLUGIN_VERSION=${PLUGIN_VERSION:-2.5.5.2}
[[ "$NACOS_VERSION" =~ ^2\.[0-9]+\.[0-9]+$ ]] || fail 'NACOS_VERSION must be a Nacos 2.x release version.'
[[ "$PLUGIN_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail 'Invalid PLUGIN_VERSION.'
for tool in gh curl jq tar unzip sha256sum install mktemp; do
  command -v "$tool" >/dev/null || fail "Required build tool not found: $tool"
done
[[ -f "$PLUGIN_JAR" ]] || fail "Plugin JAR not found: $PLUGIN_JAR"
[[ -f "$SCHEMA_SQL" ]] || fail "Schema SQL not found: $SCHEMA_SQL"
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
mkdir -p -- "$OUTPUT_DIR"
OUTPUT_DIR=$(cd -- "$OUTPUT_DIR" && pwd)
ARCHIVE_NAME="nacos-postgresql-${PLUGIN_VERSION}-linux-${ARCH}.tar.gz"
[[ ! -e "$OUTPUT_DIR/nacos" ]] || fail "Refusing to replace existing staging directory: $OUTPUT_DIR/nacos"
[[ ! -e "$OUTPUT_DIR/$ARCHIVE_NAME" ]] || fail "Refusing to replace existing archive: $OUTPUT_DIR/$ARCHIVE_NAME"
WORK_DIR=$(mktemp -d "$OUTPUT_DIR/.package-${ARCH}.XXXXXX")
trap 'rm -rf -- "$WORK_DIR"' EXIT
mkdir -p "$WORK_DIR/stage"

# Reject a thin JAR, a mismatched version, or a package without both SPI files.
JAR_ENTRIES=$(unzip -Z1 "$PLUGIN_JAR")
for entry in \
  org/postgresql/Driver.class \
  META-INF/services/com.alibaba.nacos.plugin.datasource.mapper.Mapper \
  META-INF/services/com.alibaba.nacos.plugin.datasource.dialect.DatabaseDialect \
  META-INF/maven/com.alibaba.nacos/nacos-postgresql-datasource-plugin-ext/pom.properties; do
  [[ $'\n'"$JAR_ENTRIES"$'\n' == *$'\n'"$entry"$'\n'* ]] || fail "Shaded plugin JAR missing $entry"
done
JAR_PROPERTIES=$(unzip -p "$PLUGIN_JAR" META-INF/maven/com.alibaba.nacos/nacos-postgresql-datasource-plugin-ext/pom.properties)
[[ $'\n'"${JAR_PROPERTIES//$'\r'/}"$'\n' == *$'\n'"version=$PLUGIN_VERSION"$'\n'* ]] || fail "Plugin JAR does not declare version $PLUGIN_VERSION"

NACOS_ZIP="nacos-server-${NACOS_VERSION}.zip"
echo "Downloading official Nacos ${NACOS_VERSION} (${ARCH} bundle)" >&2
gh api "repos/alibaba/nacos/releases/tags/${NACOS_VERSION}" > "$WORK_DIR/nacos-release.json"
gh release download "$NACOS_VERSION" --repo alibaba/nacos --pattern "$NACOS_ZIP" --dir "$WORK_DIR"
NACOS_URL=$(jq -er --arg name "$NACOS_ZIP" '.assets[] | select(.name == $name) | .browser_download_url' "$WORK_DIR/nacos-release.json")
NACOS_DIGEST=$(jq -r --arg name "$NACOS_ZIP" '.assets[] | select(.name == $name) | .digest // empty' "$WORK_DIR/nacos-release.json")
NACOS_SHA256=$(sha256sum "$WORK_DIR/$NACOS_ZIP" | cut -d ' ' -f 1)
if [[ -n "$NACOS_DIGEST" ]]; then
  [[ "$NACOS_DIGEST" == "sha256:$NACOS_SHA256" ]] || fail 'Official Nacos asset digest verification failed.'
  NACOS_DIGEST_VERIFIED=true
else
  NACOS_DIGEST_VERIFIED=false
  echo 'Nacos release metadata has no asset digest; recording the downloaded archive SHA-256.' >&2
fi
unzip -q "$WORK_DIR/$NACOS_ZIP" -d "$WORK_DIR/stage"
STAGE="$WORK_DIR/stage/nacos"
[[ -f "$STAGE/target/nacos-server.jar" && -f "$STAGE/conf/application.properties" ]] || fail 'Unexpected official Nacos ZIP layout.'

# The official API selects the current GA JRE 17 for the requested CPU. Its
# checksum is verified before extraction; the exact metadata is retained.
TEMURIN_API="https://api.adoptium.net/v3/assets/latest/17/hotspot?architecture=${TEMURIN_ARCH}&heap_size=normal&image_type=jre&jvm_impl=hotspot&os=linux&vendor=eclipse"
curl --fail --silent --show-error --location --retry 4 "$TEMURIN_API" -o "$WORK_DIR/temurin.json"
jq -e --arg arch "$TEMURIN_ARCH" 'length == 1 and .[0].binary.architecture == $arch and .[0].binary.os == "linux" and .[0].binary.image_type == "jre" and .[0].version.major == 17' "$WORK_DIR/temurin.json" >/dev/null
JRE_URL=$(jq -er '.[0].binary.package.link' "$WORK_DIR/temurin.json")
JRE_SHA256=$(jq -er '.[0].binary.package.checksum' "$WORK_DIR/temurin.json")
JRE_VERSION=$(jq -er '.[0].version.openjdk_version' "$WORK_DIR/temurin.json")
[[ "$JRE_URL" == https://github.com/adoptium/temurin17-binaries/releases/download/* ]] || fail 'Unexpected Temurin download host/path.'
[[ "$JRE_SHA256" =~ ^[0-9a-f]{64}$ ]] || fail 'Invalid official Temurin SHA-256.'
echo "Downloading Eclipse Temurin JRE ${JRE_VERSION} (${TEMURIN_ARCH})" >&2
curl --fail --silent --show-error --location --retry 4 "$JRE_URL" -o "$WORK_DIR/jre.tar.gz"
printf '%s  %s\n' "$JRE_SHA256" "$WORK_DIR/jre.tar.gz" | sha256sum --check --status || fail 'Temurin JRE checksum verification failed.'
mkdir -p "$STAGE/jre"
tar -xzf "$WORK_DIR/jre.tar.gz" --strip-components=1 -C "$STAGE/jre"
[[ -x "$STAGE/jre/bin/java" && -f "$STAGE/jre/release" ]] || fail 'Unexpected Temurin JRE archive layout.'

mkdir -p "$STAGE/plugins" "$STAGE/logs" "$STAGE/data" "$STAGE/provenance"
PLUGIN_NAME="nacos-postgresql-datasource-plugin-ext-${PLUGIN_VERSION}-all.jar"
install -m 0644 "$PLUGIN_JAR" "$STAGE/plugins/$PLUGIN_NAME"
install -m 0644 "$SCHEMA_SQL" "$STAGE/conf/nacos-pg.sql"
install -m 0755 "$SCRIPT_DIR/start-pg.sh" "$STAGE/bin/start-pg.sh"
install -m 0644 "$SCRIPT_DIR/postgresql.properties" "$STAGE/conf/postgresql.properties"
install -m 0644 "$SCRIPT_DIR/postgresql.env.example" "$STAGE/conf/postgresql.env.example"
install -m 0644 "$SCRIPT_DIR/README.md" "$STAGE/README-POSTGRESQL.md"
install -m 0644 "$SCRIPT_DIR/../LICENSE" "$STAGE/LICENSE.pg-plugin"
install -m 0644 "$WORK_DIR/nacos-release.json" "$STAGE/provenance/nacos-release.json"
install -m 0644 "$WORK_DIR/temurin.json" "$STAGE/provenance/temurin.json"
printf '%s\n' "$ARCH" > "$STAGE/ARCHITECTURE"
PLUGIN_SHA256=$(sha256sum "$STAGE/plugins/$PLUGIN_NAME" | cut -d ' ' -f 1)
SCHEMA_SHA256=$(sha256sum "$STAGE/conf/nacos-pg.sql" | cut -d ' ' -f 1)
jq -n \
  --arg nacosVersion "$NACOS_VERSION" --arg pluginVersion "$PLUGIN_VERSION" --arg architecture "$ARCH" \
  --arg nacosUrl "$NACOS_URL" --arg nacosSha256 "$NACOS_SHA256" --argjson nacosDigestVerified "$NACOS_DIGEST_VERIFIED" \
  --arg jreVersion "$JRE_VERSION" --arg jreUrl "$JRE_URL" --arg jreSha256 "$JRE_SHA256" \
  --arg pluginSha256 "$PLUGIN_SHA256" --arg schemaSha256 "$SCHEMA_SHA256" \
  '{nacosVersion:$nacosVersion,pluginVersion:$pluginVersion,architecture:$architecture,nacos:{url:$nacosUrl,sha256:$nacosSha256,officialAssetDigestVerified:$nacosDigestVerified},jre:{vendor:"Eclipse Temurin",version:$jreVersion,url:$jreUrl,sha256:$jreSha256,officialChecksumVerified:true},pluginSha256:$pluginSha256,schemaSha256:$schemaSha256}' \
  > "$STAGE/BUNDLE-METADATA.json"
# This complete file manifest excludes only itself and is independent of tar metadata.
(cd "$STAGE" && find . -type f ! -name SHA256SUMS -print0 | LC_ALL=C sort -z | xargs -0 sha256sum > SHA256SUMS)
# Do not execute the runtime here: packaging can also run on the other CPU.
tar --sort=name --mtime="@${SOURCE_DATE_EPOCH:-0}" --owner=0 --group=0 --numeric-owner \
  -C "$WORK_DIR/stage" -czf "$WORK_DIR/$ARCHIVE_NAME" nacos
mv -- "$STAGE" "$OUTPUT_DIR/nacos"
mv -- "$WORK_DIR/$ARCHIVE_NAME" "$OUTPUT_DIR/$ARCHIVE_NAME"
printf 'Staging directory: %s\nArchive: %s\n' "$OUTPUT_DIR/nacos" "$OUTPUT_DIR/$ARCHIVE_NAME"
