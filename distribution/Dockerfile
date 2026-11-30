# Build with the clean package.sh OUTPUT_DIR as context. Do not use a bundle
# that has been started: logs, data and local credentials are not image inputs.
FROM ubuntu:24.04
ARG TARGETARCH
ARG NACOS_VERSION=2.5.5
ARG PLUGIN_VERSION=2.5.5.1
LABEL org.opencontainers.image.title="Nacos with PostgreSQL datasource plugin" \
      org.opencontainers.image.description="Nacos 2.x, PostgreSQL datasource SPI plugin, Eclipse Temurin JRE 17; external PostgreSQL required" \
      org.opencontainers.image.version="${PLUGIN_VERSION}" \
      org.opencontainers.image.licenses="Apache-2.0 AND GPL-2.0-with-classpath-exception"
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install --yes --no-install-recommends ca-certificates curl libstdc++6 zlib1g tzdata \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 10001 nacos \
    && useradd --uid 10001 --gid 10001 --home-dir /opt/nacos --no-create-home --shell /bin/bash nacos
COPY --chown=10001:10001 nacos/ /opt/nacos/
# Fail before publishing if an architecture-specific JRE is paired with the
# wrong platform image. BuildKit populates TARGETARCH; classic builds can pass it.
RUN test -n "$TARGETARCH" \
    && test "$(cat /opt/nacos/ARCHITECTURE)" = "$TARGETARCH" \
    && test -x /opt/nacos/bin/start-pg.sh \
    && /opt/nacos/jre/bin/java -version
ENV NACOS_HOME=/opt/nacos \
    JAVA_HOME=/opt/nacos/jre \
    PATH=/opt/nacos/jre/bin:$PATH \
    NACOS_MODE=standalone
WORKDIR /opt/nacos
USER 10001:10001
EXPOSE 8848 9848 9849 7848
HEALTHCHECK --interval=15s --timeout=5s --start-period=120s --retries=4 \
  CMD curl --fail --silent --show-error http://127.0.0.1:8848/nacos/v1/console/health/readiness || exit 1
ENTRYPOINT ["/opt/nacos/bin/start-pg.sh"]
