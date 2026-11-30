#!/usr/bin/env bash
# Exercise official Nacos 2.5.5 with PostgreSQL. Response content is never logged.
set -euo pipefail
BASE_URL="${NACOS_BASE_URL:-http://127.0.0.1:8848}"
BASE_URL="${BASE_URL%/}"
NAMESPACE_ID="${NACOS_NAMESPACE_ID:-}"
GROUP="${VERIFY_GROUP:-CI_POSTGRESQL_GROUP}"
TEST_ID="${VERIFY_TEST_ID:-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}-$$}"
DATA_ID="${VERIFY_DATA_ID:-ci-postgresql-${TEST_ID}.properties}"
READY_TIMEOUT="${VERIFY_READY_TIMEOUT:-180}"
LOG_DIR="${NACOS_LOG_DIR:-${NACOS_HOME:-}/logs}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/nacos-pg-verify.XXXXXX")"
HTTP_BODY="$WORK_DIR/response.body"
HTTP_STATUS=""
CURL_ARGS=(--silent --show-error --connect-timeout 5 --max-time 20)
cleanup() { rm -rf -- "$WORK_DIR"; }
trap cleanup EXIT
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }
pass() { printf '[PASS] %s\n' "$*"; }
step() { printf '\n==> %s\n' "$*"; }
request() {
    : > "$HTTP_BODY"
    if ! HTTP_STATUS="$(curl "${CURL_ARGS[@]}" --output "$HTTP_BODY" --write-out '%{http_code}' "$@")"; then
        HTTP_STATUS="000"
    fi
}
assert_status() {
    [ "$HTTP_STATUS" = "$1" ] || fail "$2: expected HTTP $1, got $HTTP_STATUS (response body suppressed)."
}
assert_publish_result() {
    assert_status 200 "$1"
    jq -e 'type == "object" and .code == 0 and .data == true' "$HTTP_BODY" >/dev/null ||
        fail "$1: expected a Nacos v2 success envelope with data=true."
}
get_config() {
    local expected_content="$1" description="$2" attempt
    local args=(--get "$BASE_URL/nacos/v2/cs/config"
        --data-urlencode "dataId=$DATA_ID" --data-urlencode "group=$GROUP"
        --data-urlencode "namespaceId=$NAMESPACE_ID")
    # Writes reach PostgreSQL before the asynchronous dump cache. A stale 200
    # must be retried too. Beta selection uses client IP, not a grayName query.
    for attempt in {1..30}; do
        request "${args[@]}"
        if [ "$HTTP_STATUS" = 200 ] && jq -e --arg content "$expected_content" \
            'type == "object" and .code == 0 and .data == $content' "$HTTP_BODY" >/dev/null; then return 0; fi
        if [ "$HTTP_STATUS" != 200 ] && [ "$HTTP_STATUS" != 404 ]; then break; fi
        sleep 1
    done
    fail "$description: exact expected configuration was not visible (HTTP $HTTP_STATUS)."
}
request_beta() {
    request --get "$BASE_URL/nacos/v1/cs/configs?beta=true" \
        --data-urlencode "dataId=$DATA_ID" --data-urlencode "group=$GROUP" \
        --data-urlencode "tenant=$NAMESPACE_ID"
    assert_status 200 "query persisted beta configuration"
}
assert_beta() {
    request_beta
    jq -e --arg content "$1" --arg data_id "$DATA_ID" --arg group "$GROUP" \
        '.code == 200 and .data.dataId == $data_id and .data.group == $group and .data.content == $content and .data.betaIps == "127.0.0.1"' \
        "$HTTP_BODY" >/dev/null || fail "Persisted beta configuration or IP rule is incorrect."
}
assert_deleted_beta() {
    request_beta
    jq -e 'type == "object" and .code == 200 and has("data") and .data == null' \
        "$HTTP_BODY" >/dev/null || fail "Deleted beta configuration remains in PostgreSQL."
}
get_deleted_config() {
    local attempt
    for attempt in {1..30}; do
        request --get "$BASE_URL/nacos/v2/cs/config" \
            --data-urlencode "dataId=$DATA_ID" --data-urlencode "group=$GROUP" \
            --data-urlencode "namespaceId=$NAMESPACE_ID"
        if [ "$HTTP_STATUS" = 404 ]; then return 0; fi
        sleep 1
    done
    fail "Deleted formal configuration did not become HTTP 404 (last HTTP $HTTP_STATUS)."
}
publish_formal() {
    request --request POST "$BASE_URL/nacos/v2/cs/config" \
        --data-urlencode "dataId=$DATA_ID" --data-urlencode "group=$GROUP" \
        --data-urlencode "namespaceId=$NAMESPACE_ID" --data-urlencode "content=$1" \
        --data-urlencode "appName=ci-postgresql-e2e" --data-urlencode "type=properties" \
        --data-urlencode "desc=$2" --data-urlencode "srcUser=ci-e2e"
    assert_publish_result "publish formal configuration"
}
publish_beta() {
    request --request POST "$BASE_URL/nacos/v2/cs/config" --header 'betaIps: 127.0.0.1' \
        --data-urlencode "dataId=$DATA_ID" --data-urlencode "group=$GROUP" \
        --data-urlencode "namespaceId=$NAMESPACE_ID" --data-urlencode "content=$1" \
        --data-urlencode "appName=ci-postgresql-e2e" --data-urlencode "type=properties" \
        --data-urlencode "srcUser=ci-e2e"
    assert_publish_result "publish beta configuration"
}
delete_config() {
    local gray_name="${1:-}"
    local args=(--get --request DELETE "$BASE_URL/nacos/v2/cs/config"
        --data-urlencode "dataId=$DATA_ID" --data-urlencode "group=$GROUP"
        --data-urlencode "namespaceId=$NAMESPACE_ID")
    # Nacos 2.5.5 DELETE forwards tag as the gray name.
    if [ -n "$gray_name" ]; then args+=(--data-urlencode "tag=$gray_name"); fi
    request "${args[@]}"
    assert_publish_result "delete ${gray_name:-formal} configuration"
}
request_history() {
    request --get "$BASE_URL/nacos/v1/cs/history?search=accurate" \
        --data-urlencode "dataId=$DATA_ID" --data-urlencode "group=$GROUP" \
        --data-urlencode "tenant=$NAMESPACE_ID" --data-urlencode "pageNo=1" --data-urlencode "pageSize=100"
    assert_status 200 "read configuration history"
    jq -e 'type == "object" and (.pageItems | type == "array")' "$HTTP_BODY" >/dev/null ||
        fail "History response is not a Nacos v1 Page."
}
history_failure() {
    # Only this suite's identity and selected non-secret metadata are emitted.
    jq -c --arg data_id "$DATA_ID" '[.pageItems[]? | select(.dataId == $data_id) |
        {id,opType,publishType,grayName,extInfo:(try (.extInfo | fromjson | {c_desc,type,src_user,gray_name}) catch "invalid JSON")}]' \
        "$HTTP_BODY" >&2 || true
    fail "$*"
}
assert_history() {
    local operation="$1" expected_content="$2" publish_type="$3" gray_name="$4" description="${5:-}"
    local nid expected_md5
    request_history
    # Keep opType exact: the plugin must normalize legacy PostgreSQL CHAR(10).
    if ! nid="$(jq -er --arg data_id "$DATA_ID" --arg group "$GROUP" --arg tenant "$NAMESPACE_ID" \
        --arg operation "$operation" --arg publish_type "$publish_type" --arg gray_name "$gray_name" '
        [.pageItems[] | select(.dataId == $data_id and .group == $group and (.tenant // "") == $tenant
            and .opType == $operation and .publishType == $publish_type and .grayName == $gray_name)]
        | if length == 1 then .[0].id | tostring else empty end' "$HTTP_BODY")"; then
        history_failure "Expected exactly one $publish_type/$gray_name history row for opType=$operation."
    fi
    if [ "$publish_type" = formal ]; then
        jq -e --arg nid "$nid" --arg description "$description" '
            .pageItems[] | select((.id | tostring) == $nid) | .extInfo | fromjson |
            .c_desc == $description and .type == "properties" and .src_user == "ci-e2e"' \
            "$HTTP_BODY" >/dev/null || history_failure "Formal history metadata is incorrect."
    else
        jq -e --arg nid "$nid" '
            .pageItems[] | select((.id | tostring) == $nid) | .extInfo | fromjson |
            .gray_name == "beta" and .src_user == "ci-e2e" and (.gray_rule | type == "string")
            and (.gray_rule | fromjson | .type == "beta" and .expr == "127.0.0.1" and .version == "1.0.0")' \
            "$HTTP_BODY" >/dev/null || history_failure "Gray history metadata is incorrect."
    fi
    # The list mapper intentionally omits content/MD5. Check the detail endpoint.
    request --get "$BASE_URL/nacos/v1/cs/history" \
        --data-urlencode "dataId=$DATA_ID" --data-urlencode "group=$GROUP" \
        --data-urlencode "tenant=$NAMESPACE_ID" --data-urlencode "nid=$nid"
    assert_status 200 "read history detail nid=$nid"
    expected_md5="$(printf '%s' "$expected_content" | md5sum)"
    expected_md5="${expected_md5%% *}"
    jq -e --arg nid "$nid" --arg data_id "$DATA_ID" --arg group "$GROUP" --arg tenant "$NAMESPACE_ID" \
        --arg operation "$operation" --arg content "$expected_content" --arg md5 "$expected_md5" \
        --arg publish_type "$publish_type" --arg gray_name "$gray_name" '
        type == "object" and (.id | tostring) == $nid and .dataId == $data_id and .group == $group
        and (.tenant // "") == $tenant and .opType == $operation and .content == $content and .md5 == $md5
        and .publishType == $publish_type and .grayName == $gray_name and (.extInfo | type == "string")' \
        "$HTTP_BODY" >/dev/null || fail "History detail nid=$nid did not retain exact content, MD5 and metadata."
}
wait_until_ready() {
    local deadline=$((SECONDS + READY_TIMEOUT))
    step "Waiting up to ${READY_TIMEOUT}s for Nacos readiness"
    while [ "$SECONDS" -lt "$deadline" ]; do
        request --get "$BASE_URL/nacos/v1/console/health/readiness"
        if [ "$HTTP_STATUS" = 200 ] && [ "$(<"$HTTP_BODY")" = OK ]; then
            pass "Nacos readiness returned HTTP 200 / OK"; return 0
        fi
        sleep 2
    done
    fail "Nacos readiness timed out (last HTTP $HTTP_STATUS)."
}
check_logs() {
    local bad_files
    [ -n "${NACOS_HOME:-}${NACOS_LOG_DIR:-}" ] || fail "Set NACOS_HOME or NACOS_LOG_DIR to inspect logs."
    [ -d "$LOG_DIR" ] || fail "Nacos log directory does not exist: $LOG_DIR"
    shopt -s nullglob globstar
    local logs=("$LOG_DIR"/**/*.log "$LOG_DIR"/**/*.out)
    shopt -u nullglob globstar
    [ "${#logs[@]}" -gt 0 ] || fail "No Nacos log files found."
    bad_files="$(grep -Eil \
        -e 'ERROR.*MapperManager|MapperManager.*(ERROR|Exception|not found|failed)' \
        -e 'ERROR.*PostgreSQL|PostgreSQL.*(ERROR|Exception|failed)' \
        -e 'PSQLException|CannotGetJdbcConnectionException|DataAccessException|\[db-error\]' \
        -- "${logs[@]}" || true)"
    if [ -n "$bad_files" ]; then
        printf '[FAIL] Suspicious logs: %s\n' "$bad_files" >&2
        fail "MapperManager/PostgreSQL/JDBC log scan failed."
    fi
    pass "No MapperManager/PostgreSQL/JDBC failures in ${#logs[@]} log files"
}
for tool in curl jq md5sum; do command -v "$tool" >/dev/null || fail "Required command not found: $tool"; done
case "$READY_TIMEOUT" in ''|*[!0-9]*) fail "VERIFY_READY_TIMEOUT must be an integer" ;; esac
CONTENT_ONE=$'mode=full\ncolor=blue\n'
CONTENT_TWO=$'mode=full\ncolor=green\nrevision=2\n'
GRAY_CONTENT=$'mode=beta\ncolor=gray\n'
DESCRIPTION_ONE='CI PostgreSQL create'
DESCRIPTION_TWO='CI PostgreSQL update'
wait_until_ready
step "Preparing isolated test identity: dataId=$DATA_ID group=$GROUP"
request_history
jq -e '.totalCount == 0 and (.pageItems | length) == 0' "$HTTP_BODY" >/dev/null ||
    fail "Test identity has existing history; use a unique VERIFY_TEST_ID."
step "1/8 publish and get formal configuration"
publish_formal "$CONTENT_ONE" "$DESCRIPTION_ONE"
get_config "$CONTENT_ONE" "get newly published formal configuration"
pass "Formal publish and exact-content get succeeded"
step "2/8 verify INSERT history list/detail and ext_info"
assert_history I "$CONTENT_ONE" formal "" "$DESCRIPTION_ONE"
pass "Formal INSERT history content, MD5 and metadata verified"
step "3/8 update and get formal configuration"
publish_formal "$CONTENT_TWO" "$DESCRIPTION_TWO"
get_config "$CONTENT_TWO" "get updated formal configuration"
pass "Formal update and exact-content get succeeded"
step "4/8 verify previous content in UPDATE history"
assert_history U "$CONTENT_ONE" formal "" "$DESCRIPTION_ONE"
pass "Formal UPDATE history retains previous content and metadata"
step "5/8 publish, read and delete beta gray configuration"
publish_beta "$GRAY_CONTENT"
assert_beta "$GRAY_CONTENT"
get_config "$GRAY_CONTENT" "get beta configuration by client IP"
assert_history I "$GRAY_CONTENT" gray beta
delete_config beta
assert_deleted_beta
get_config "$CONTENT_TWO" "formal configuration survives beta deletion"
assert_history D "$GRAY_CONTENT" gray beta
pass "Gray CRUD/history verified; formal configuration survives gray deletion"
step "6/8 delete formal configuration"
delete_config
pass "Formal delete returned data=true"
step "7/8 verify deleted formal configuration returns HTTP 404"
get_deleted_config
pass "Deleted formal configuration is absent"
step "8/8 verify DELETE history retains last content"
assert_history D "$CONTENT_TWO" formal "" "$DESCRIPTION_TWO"
pass "Formal DELETE history retains content, MD5 and metadata"
check_logs
printf '\n[PASS] Nacos PostgreSQL formal CRUD, beta CRUD, history list/detail and logs verified.\n'
