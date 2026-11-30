#!/usr/bin/env bash
# Called only after built JAR and both native distributions passed integration.
set -euo pipefail
: "${RELEASE_TAG:?}" "${PLUGIN_VERSION:?}" "${NACOS_VERSION:?}" "${ARTIFACT_NAME:?}" "${GITHUB_SHA:?}"
cp distribution/README.md release-assets/DISTRIBUTION-README.md
rm release-assets/PLUGIN-SHA256SUMS
for arch in amd64 arm64; do
    test -s "release-assets/nacos-postgresql-$PLUGIN_VERSION-linux-$arch.tar.gz"
    test -s "release-assets/nacos-postgresql-$PLUGIN_VERSION-image-$arch.tar.gz"
    test -s "release-assets/BUNDLE-METADATA-$arch.json"
done
cat > release-assets/VERIFICATION.md <<EOF
# Nacos $NACOS_VERSION with PostgreSQL — $RELEASE_TAG

Source commit: $GITHUB_SHA

[Build and verification run](https://github.com/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID)

This community distribution bundles official Nacos $NACOS_VERSION, the PostgreSQL
plugin $PLUGIN_VERSION and an Eclipse Temurin Java 17 runtime. The database is
external. See DISTRIBUTION-README.md for database setup, binary startup and docker load.

| Target | Binary (bundled JRE) | Offline Docker image |
| --- | --- | --- |
| Linux amd64 (x86_64) | nacos-postgresql-$PLUGIN_VERSION-linux-amd64.tar.gz | nacos-postgresql-$PLUGIN_VERSION-image-amd64.tar.gz |
| Linux arm64 (aarch64) | nacos-postgresql-$PLUGIN_VERSION-linux-arm64.tar.gz | nacos-postgresql-$PLUGIN_VERSION-image-arm64.tar.gz |

The standalone plugin is $ARTIFACT_NAME. nacos-pg.sql is for a fresh empty database.
SHA256SUMS covers all assets; the per-architecture BUNDLE-METADATA JSON records
upstream sources, SHA-256 values and runtime versions. Nacos/Java license files are
retained in the archives. This is a community bundle, not an official Nacos release.

Release $PLUGIN_VERSION supersedes 2.5.5.1. It fixes inherited history cleanup
that could delete recent history sharing a configuration id with expired rows,
including unrelated configurations whose INSERT histories share id=0.
Cleanup now uses unique history keys (nid), a strict cutoff and bounded batches.

Publication gates:

- Maven clean verify uses a real embedded PostgreSQL, including legacy CHAR(10)
  and fresh VARCHAR(10) history operation types, projections and gray filtering.
  Retention tests cover old/recent histories sharing one configuration id,
  unrelated configurations sharing INSERT id=0, the exact cutoff boundary,
  zero/one/multiple-row limits and repeated cleanup.
- Official Nacos $NACOS_VERSION runs with PostgreSQL 16 and the built plugin.
- The binary and image are tested separately on native amd64 and arm64 runners.
- Each suite verifies readiness, exact formal CRUD content, beta publication and
  deletion, surviving formal content, history I/U/D, content/MD5 detail, ext_info,
  publish_type, gray_name and PostgreSQL/JDBC exception logs.
- Bundled plugin and SQL bytes must equal the independently published assets.
- After upload to this Release, both architectures download its actual assets,
  verify SHA256SUMS, reload offline Docker images and repeat all three suites
  (standalone JAR, extracted binary, loaded image) against a fresh PostgreSQL 16.
- The final publish job makes this Release public only after both downloaded
  architectures pass. A draft means publication checks have not finished.

CI uses a dedicated disposable database with authentication disabled on Nacos;
set production authentication and cluster settings before deploying publicly.
EOF
(cd release-assets && sha256sum "$ARTIFACT_NAME" nacos-pg.sql \
    nacos-postgresql-*.tar.gz BUNDLE-METADATA-*.json DISTRIBUTION-README.md VERIFICATION.md > SHA256SUMS)
(cd release-assets && sha256sum --check --strict SHA256SUMS)
