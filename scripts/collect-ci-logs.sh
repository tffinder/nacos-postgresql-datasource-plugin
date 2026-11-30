#!/usr/bin/env bash
# Collect only selected CI runtime logs, excluding configuration and HTTP bodies.
set -euo pipefail
OUT="${RUNNER_TEMP:?}/diagnostics"
mkdir -p "$OUT"
shopt -s nullglob globstar
index=0
for source in "$RUNNER_TEMP"/nacos-*/**/logs/**/*.log "$RUNNER_TEMP"/nacos-*/**/logs/**/*.out \
    "$RUNNER_TEMP"/nacos-distribution.*/launcher.out "$RUNNER_TEMP"/nacos-distribution.*/container.out; do
    [ -f "$source" ] || continue
    index=$((index + 1))
    sed -E \
        -e 's/((access_?token|id_?token|refresh_?token|authorization|password|passwd|db\.password[^=[:space:]]*)[=:])[[:space:]]*[^[:space:],;&]+/\1[REDACTED]/Ig' \
        -e 's/("?(access_?token|id_?token|refresh_?token|password|passwd|authorization|secret)"?[[:space:]]*:[[:space:]]*")[^"]+"/\1[REDACTED]"/Ig' \
        -e 's/(Bearer )[A-Za-z0-9._~+\/-]+=*/\1[REDACTED]/g' \
        "$source" > "$OUT/$index-$(basename -- "$source")"
done
printf 'Collected %s redacted runtime log files.\n' "$index"
