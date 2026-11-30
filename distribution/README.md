# Nacos 2.5.5 + PostgreSQL: Linux binary and offline image bundles

This distribution adds the PostgreSQL datasource plugin `2.5.5.2` and an architecture-specific Eclipse Temurin JRE 17 to the official Nacos `2.5.5` binary release. PostgreSQL is a separate service; neither the binary archive nor the image contains a database. These packages target Nacos 2.x, not Nacos 3.x.

## Release files

| CPU | Binary distribution, including JRE | Offline Docker image |
| --- | --- | --- |
| x86_64 / amd64 | `nacos-postgresql-2.5.5.2-linux-amd64.tar.gz` | `nacos-postgresql-2.5.5.2-image-amd64.tar.gz` |
| aarch64 / arm64 | `nacos-postgresql-2.5.5.2-linux-arm64.tar.gz` | `nacos-postgresql-2.5.5.2-image-arm64.tar.gz` |

Use the package matching `uname -m`. The binaries require Linux with glibc and the normal Java runtime system libraries (`libstdc++6`, `zlib1g`, and CA certificates). The image provides them on Ubuntu 24.04. The archive is not an Alpine/musl, macOS, or Windows runtime. Native runners verify each architecture during the release process; inspect the release's verification report for the result of that particular build.

Verify downloaded files against the release's `SHA256SUMS` before use. Each binary package also contains `nacos/SHA256SUMS` for its unpacked files and `nacos/BUNDLE-METADATA.json` with upstream URLs, versions, architecture, and hashes. `nacos/provenance/` retains the source release metadata. The original Nacos configuration and licenses, JRE legal notices, and the plugin license are preserved.

## Prepare PostgreSQL

Create a dedicated, empty database and a role that owns its schema, then import the included SQL once. For example, after extracting the archive:

```bash
tar -xzf nacos-postgresql-2.5.5.2-linux-amd64.tar.gz
(cd nacos && sha256sum --check SHA256SUMS)
PGHOST=postgres.example.internal PGPORT=5432 PGUSER=nacos PGDATABASE=nacos \
  psql --set=ON_ERROR_STOP=1 --file=nacos/conf/nacos-pg.sql
```

The SQL is for a fresh database. Do not run it against an existing deployment as an upgrade procedure; back up and review schema migrations separately. PostgreSQL credentials are supplied by the operator. Database initialization is deliberately not performed by the launcher or container.

## Run the binary distribution

No separate Java installation is needed. Set the connection variables and use the included foreground launcher:

```bash
export NACOS_MODE=standalone
export NACOS_DB_URL='jdbc:postgresql://postgres.example.internal:5432/nacos'
export NACOS_DB_USER='nacos'
read -rsp 'PostgreSQL password: ' NACOS_DB_PASSWORD; echo
export NACOS_DB_PASSWORD
bash nacos/bin/start-pg.sh
```

The process remains in the foreground and receives termination signals directly. For a server installation, run it under a service manager with a dedicated unprivileged user and an environment file readable only by that user. Stop it with the service manager or `SIGTERM`. Keep the extracted `data/` and `logs/` writable by that user. For unattended execution, set the environment through your service manager rather than adding secrets to the command line.

`start-pg.sh` always uses the bundled JRE and loads the upstream `conf/application.properties`, followed by `conf/postgresql.properties`. The latter selects the PostgreSQL platform and resolves the three database variables at runtime; it contains no password values. Use this launcher instead of the upstream background-only `startup.sh` for these bundles. Extra command-line arguments are forwarded to Nacos, for example `--server.port=8850`.

## Load and run the offline image

On the matching CPU architecture:

```bash
gzip -dc nacos-postgresql-2.5.5.2-image-amd64.tar.gz | docker load
# Copy the included example, replace its connection values, and restrict access.
cp nacos/conf/postgresql.env.example nacos-postgresql.env
chmod 600 nacos-postgresql.env
# Edit nacos-postgresql.env before the next command.
docker run --detach --name nacos-postgresql \
  --env-file ./nacos-postgresql.env \
  --publish 127.0.0.1:8848:8848 --publish 127.0.0.1:9848:9848 \
  --mount source=nacos-pg-data,target=/opt/nacos/data \
  --mount source=nacos-pg-logs,target=/opt/nacos/logs \
  nacos-postgresql:2.5.5.2-amd64

docker logs --follow nacos-postgresql
```

For ARM64 substitute `arm64` in the image archive and image tag. `docker load` needs no registry access. The container needs network access to your external PostgreSQL service. Inside a container, `127.0.0.1` identifies that container, not the database host. The container runs as UID/GID `10001:10001`; pre-created bind-mounted directories must be writable by that identity. Named volumes created from this image inherit the image directory ownership.

Default HTTP console/API: `http://127.0.0.1:8848/nacos/`. Client gRPC uses port `9848`; cluster peer gRPC and Raft use `9849` and `7848`. The built-in image health check queries `/nacos/v1/console/health/readiness` on the default port. If you override the HTTP port or context path, override the Docker health check accordingly. Readiness alone is not a PostgreSQL CRUD/history test; release verification runs those separately.

The default follows the upstream standalone configuration with authentication disabled. The example binds published ports to loopback. Before exposing the service beyond a trusted environment, configure unique authentication secrets and the appropriate network access controls. Set `NACOS_AUTH_ENABLE=true`, `NACOS_AUTH_TOKEN` (Base64 encoding of at least 32 random bytes), and unique `NACOS_AUTH_IDENTITY_KEY`/`NACOS_AUTH_IDENTITY_VALUE` together, then initialize the administrator account according to the [official authentication documentation](https://nacos.io/en/docs/v2/guide/user/auth/). No administrator password or reusable secret is supplied by this distribution.

## Configuration reference

| Variable | Meaning |
| --- | --- |
| `NACOS_DB_URL` | Required PostgreSQL JDBC URL, starting with `jdbc:postgresql://`. Add PostgreSQL JDBC options such as `sslmode=verify-full` as appropriate for your database. |
| `NACOS_DB_USER` | Required database role. |
| `NACOS_DB_PASSWORD` | Required environment variable; an explicitly empty value is allowed for externally configured passwordless authentication. |
| `NACOS_MODE` | `standalone` by default; `cluster` is also supported. |
| `NACOS_SERVERS` | Comma-separated Nacos HTTP `host:port` members in cluster mode; alternatively provide `conf/cluster.conf`. |
| `NACOS_JAVA_OPTS` | Whitespace-separated JVM options; default `-Xms512m -Xmx512m`. No shell evaluation is performed. |
| `JAVA_TOOL_OPTIONS` | JVM-level options when an option needs embedded whitespace; consider that Java itself logs this variable, so do not put secrets in it. |
| `NACOS_AUTH_ENABLE` | Optional auth override; otherwise upstream `application.properties` controls it. |
| `NACOS_AUTH_TOKEN` | Optional Base64 auth secret. Never reuse an example value. |
| `NACOS_AUTH_IDENTITY_KEY` / `NACOS_AUTH_IDENTITY_VALUE` | Optional server-to-server identity settings. |

Cluster mode requires multiple Nacos instances sharing PostgreSQL and reachable peer addresses; changing `NACOS_MODE` alone does not create a cluster. Supply the member list and route the relevant ports. For other Nacos options, configure `conf/application.properties` or pass supported Nacos arguments. Avoid mounting an empty directory over all of `conf/`, which hides the supplied PostgreSQL and logging files.

## Build from this repository

Build and verify the shaded plugin first, then run from the repository root on Linux with Bash, GitHub CLI (authenticated through `GH_TOKEN`), `curl`, `jq`, GNU tar/coreutils/findutils, and `unzip`:

```bash
bash distribution/package.sh amd64 \
  nacos-postgresql-datasource-plugin-ext/target/nacos-postgresql-datasource-plugin-ext-2.5.5.2-all.jar \
  nacos-postgresql-datasource-plugin-ext/src/main/resources/schema/nacos-pg.sql \
  "$PWD/out/amd64"

docker build --platform linux/amd64 --build-arg TARGETARCH=amd64 \
  --file distribution/Dockerfile \
  --tag nacos-postgresql:2.5.5.2-amd64 "$PWD/out/amd64"

docker save nacos-postgresql:2.5.5.2-amd64 | gzip -n \
  > out/amd64/nacos-postgresql-2.5.5.2-image-amd64.tar.gz
```

For ARM64 use `arm64` and a native ARM64 runner for the image build and runtime tests. The package command itself can download either CPU's JRE without executing it. Its four positional arguments are architecture, shaded plugin JAR, schema SQL, and output directory. It creates `OUTPUT_DIR/nacos` plus the corresponding binary archive and refuses to overwrite an existing stage/archive. Keep that stage untouched for the Docker build; extract the tarball to a separate directory for testing so logs, data, and local configuration cannot leak into the image.

Versions default to `NACOS_VERSION=2.5.5` and `PLUGIN_VERSION=2.5.5.2`. The Nacos archive is fetched from `alibaba/nacos` on GitHub. If GitHub supplies a SHA-256 asset digest it must match; when that metadata is absent, the bundle records its computed hash and `officialAssetDigestVerified=false`. The JRE is selected through the official [Adoptium API](https://api.adoptium.net/v3/assets/latest/17/hotspot?architecture=x64&heap_size=normal&image_type=jre&jvm_impl=hotspot&os=linux&vendor=eclipse); its official metadata checksum must match before extraction. Both architectures resolve the current GA JRE 17 separately and retain their exact resolved version and source hash, so later rebuilds may select a newer JRE. `SOURCE_DATE_EPOCH` controls archive timestamps; it does not pin upstream runtime selection or the Ubuntu base image. Packaging is not a substitute for native binary/image integration tests and independent downloaded-release verification.
