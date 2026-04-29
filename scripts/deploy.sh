#!/usr/bin/env bash
# =============================================================================
# deploy.sh — One command to go from Python code to a live SPCS service function.
#
#   ./scripts/deploy.sh                     Build, push, deploy, wait for READY, smoke test
#   ./scripts/deploy.sh --dry-run           Show rendered pre-flight + SQL + spec without executing
#   ./scripts/deploy.sh --cleanup           Tear down function, service, pool, image repo, stage
#   ./scripts/deploy.sh --cleanup --deep    Also drop the warehouse
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="${SCRIPT_DIR}/.."
CFG="${ROOT}/config.env"

if [[ ! -f "${CFG}" ]]; then
    echo "ERROR: config.env not found. Copy the template and fill it in:"
    echo "  cp config.env.example config.env"
    echo "  # then edit config.env"
    exit 1
fi

set -a; source "${CFG}"; set +a

# Defaults for new keys so older config.env files still work.
: "${AUTO_CREATE_OBJECTS:=true}"
: "${PIP_PACKAGES:=}"
: "${SMOKE_TEST_SQL:=}"
: "${CONTAINER_CPU_REQUEST:=1}"
: "${CONTAINER_CPU_LIMIT:=2}"
: "${CONTAINER_MEMORY_REQUEST:=2Gi}"
: "${CONTAINER_MEMORY_LIMIT:=4Gi}"

MODE="${1:-deploy}"
DEEP="${2:-}"

# -- Extract just the types from SF_FUNCTION_ARGS for DROP FUNCTION --
# "x FLOAT, y VARCHAR" -> "FLOAT, VARCHAR"
SF_FUNCTION_ARGS_TYPES=$(echo "${SF_FUNCTION_ARGS}" | sed -E 's/[a-zA-Z_][a-zA-Z0-9_]* +//g')

# -- Render a template file: replace __VAR__ placeholders with config values --
render() {
    local src="$1"
    sed \
        -e "s|__SF_DATABASE__|${SF_DATABASE}|g" \
        -e "s|__SF_SCHEMA__|${SF_SCHEMA}|g" \
        -e "s|__SF_WAREHOUSE__|${SF_WAREHOUSE}|g" \
        -e "s|__SF_FUNCTION_NAME__|${SF_FUNCTION_NAME}|g" \
        -e "s|__SF_FUNCTION_ARGS__|${SF_FUNCTION_ARGS}|g" \
        -e "s|__SF_FUNCTION_ARGS_TYPES__|${SF_FUNCTION_ARGS_TYPES}|g" \
        -e "s|__SF_FUNCTION_RETURN_TYPE__|${SF_FUNCTION_RETURN_TYPE}|g" \
        -e "s|__IMAGE_REPO__|${IMAGE_REPO}|g" \
        -e "s|__IMAGE_NAME__|${IMAGE_NAME}|g" \
        -e "s|__IMAGE_TAG__|${IMAGE_TAG}|g" \
        -e "s|__COMPUTE_POOL__|${COMPUTE_POOL}|g" \
        -e "s|__COMPUTE_POOL_INSTANCE__|${COMPUTE_POOL_INSTANCE}|g" \
        -e "s|__COMPUTE_POOL_SUSPEND_SECS__|${COMPUTE_POOL_SUSPEND_SECS}|g" \
        -e "s|__SERVICE_NAME__|${SERVICE_NAME}|g" \
        -e "s|__ENDPOINT_NAME__|${ENDPOINT_NAME}|g" \
        -e "s|__SERVICE_ROUTE__|${SERVICE_ROUTE}|g" \
        -e "s|__CONTAINER_CPU_REQUEST__|${CONTAINER_CPU_REQUEST}|g" \
        -e "s|__CONTAINER_CPU_LIMIT__|${CONTAINER_CPU_LIMIT}|g" \
        -e "s|__CONTAINER_MEMORY_REQUEST__|${CONTAINER_MEMORY_REQUEST}|g" \
        -e "s|__CONTAINER_MEMORY_LIMIT__|${CONTAINER_MEMORY_LIMIT}|g" \
        "${src}"
}

# -- Run rendered SQL file against Snowflake --
run_sql() {
    local src="$1"
    local tmp; tmp=$(mktemp /tmp/spcs_XXXX.sql)
    render "${src}" > "${tmp}"
    echo "  Running: $(basename "${src}")"
    snow sql -c "${SNOW_CONNECTION}" -f "${tmp}" 2>&1 | sed 's/^/    /'
    rm -f "${tmp}"
}

# -- Run an inline SQL statement --
run_sql_inline() {
    local q="$1"
    snow sql -c "${SNOW_CONNECTION}" -q "${q}" 2>&1 | sed 's/^/    /'
}

# -- Detect container runtime --
runtime() {
    if command -v podman &>/dev/null && podman machine info &>/dev/null 2>&1; then
        echo "podman"
    elif command -v docker &>/dev/null; then
        echo "docker"
    else
        echo "ERROR: Neither podman nor docker found." >&2; exit 1
    fi
}

# -- Build the pre-flight DDL (idempotent) --
preflight_sql() {
    if [[ "${AUTO_CREATE_OBJECTS}" == "true" ]]; then
        cat <<EOF
CREATE DATABASE IF NOT EXISTS ${SF_DATABASE};
CREATE SCHEMA   IF NOT EXISTS ${SF_DATABASE}.${SF_SCHEMA};
CREATE WAREHOUSE IF NOT EXISTS ${SF_WAREHOUSE}
    WITH WAREHOUSE_SIZE = 'XSMALL'
         AUTO_SUSPEND = 60
         AUTO_RESUME = TRUE;
EOF
    else
        echo "-- AUTO_CREATE_OBJECTS=false; skipping DB/schema/warehouse creation."
    fi
}

# =============================================================================
# --dry-run: show everything that would execute
# =============================================================================
if [[ "${MODE}" == "--dry-run" ]]; then
    echo "=== Pre-flight SQL ==="
    preflight_sql
    echo ""
    echo "=== 01_setup.sql (rendered) ==="
    render "${ROOT}/sql/01_setup.sql"
    echo ""
    echo "=== spec.yaml (rendered) ==="
    render "${ROOT}/docker/spec.yaml"
    echo ""
    echo "=== Docker build args ==="
    echo "    --build-arg PIP_PACKAGES=\"${PIP_PACKAGES}\""
    echo ""
    echo "=== 02_cleanup.sql (rendered) ==="
    render "${ROOT}/sql/02_cleanup.sql"
    if [[ -n "${SMOKE_TEST_SQL}" ]]; then
        echo ""
        echo "=== Smoke test SQL ==="
        echo "    ${SMOKE_TEST_SQL}"
    fi
    exit 0
fi

# =============================================================================
# --cleanup [--deep]: tear down
# =============================================================================
if [[ "${MODE}" == "--cleanup" ]]; then
    echo "=== Tearing down SPCS resources ==="
    run_sql "${ROOT}/sql/02_cleanup.sql"
    if [[ "${DEEP}" == "--deep" ]]; then
        echo ""
        echo "=== Deep cleanup: dropping warehouse ${SF_WAREHOUSE} ==="
        run_sql_inline "DROP WAREHOUSE IF EXISTS ${SF_WAREHOUSE};"
    else
        echo ""
        echo "Warehouse ${SF_WAREHOUSE} preserved. Use --cleanup --deep to drop it."
    fi
    echo ""
    echo "Done."
    exit 0
fi

# =============================================================================
# deploy (default)
# =============================================================================
RT=$(runtime)
echo "Container runtime: ${RT}"
echo "Config:"
echo "  Connection:  ${SNOW_CONNECTION}"
echo "  Database:    ${SF_DATABASE}.${SF_SCHEMA}"
echo "  Warehouse:   ${SF_WAREHOUSE}"
echo "  Function:    ${SF_FUNCTION_NAME}(${SF_FUNCTION_ARGS}) -> ${SF_FUNCTION_RETURN_TYPE}"
echo "  Service:     ${SERVICE_NAME}"
echo "  Pool:        ${COMPUTE_POOL} (${COMPUTE_POOL_INSTANCE})"
echo "  Pip pkgs:    ${PIP_PACKAGES:-<none>}"
echo ""

# -- Pre-flight [0]: connection test ------------------------------------------
echo "=== [0/7] Testing Snowflake connection ==="
if ! snow connection test -c "${SNOW_CONNECTION}" 2>&1 | sed 's/^/    /'; then
    echo ""
    echo "ERROR: connection '${SNOW_CONNECTION}' failed. Available connections:"
    snow connection list 2>&1 | sed 's/^/    /'
    exit 1
fi

# -- Pre-flight [1]: auto-create DB / schema / warehouse ----------------------
echo ""
echo "=== [1/7] Pre-flight (auto-create: ${AUTO_CREATE_OBJECTS}) ==="
if [[ "${AUTO_CREATE_OBJECTS}" == "true" ]]; then
    PRE_TMP=$(mktemp /tmp/spcs_pre_XXXX.sql)
    preflight_sql > "${PRE_TMP}"
    snow sql -c "${SNOW_CONNECTION}" -f "${PRE_TMP}" 2>&1 | sed 's/^/    /'
    rm -f "${PRE_TMP}"
else
    echo "    Skipping (AUTO_CREATE_OBJECTS=false)."
fi

# -- Step 2: Ensure image repo exists and get registry URL --------------------
echo ""
echo "=== [2/7] Creating image repository ==="
run_sql_inline "CREATE IMAGE REPOSITORY IF NOT EXISTS ${SF_DATABASE}.${SF_SCHEMA}.${IMAGE_REPO};"

echo ""
echo "=== [3/7] Detecting registry URL ==="
REGISTRY_URL=$(snow sql -c "${SNOW_CONNECTION}" \
    -q "SHOW IMAGE REPOSITORIES LIKE '${IMAGE_REPO}' IN SCHEMA ${SF_DATABASE}.${SF_SCHEMA}" \
    --format json 2>/dev/null | python3 -c "
import sys, json
for r in json.load(sys.stdin):
    if 'repository_url' in r:
        print(r['repository_url']); break
" 2>/dev/null || true)

if [[ -z "${REGISTRY_URL:-}" ]]; then
    echo "ERROR: Could not detect registry URL."
    echo "Run: SHOW IMAGE REPOSITORIES IN SCHEMA ${SF_DATABASE}.${SF_SCHEMA};"
    exit 1
fi
FULL_IMAGE="${REGISTRY_URL}/${IMAGE_NAME}:${IMAGE_TAG}"
echo "    Image: ${FULL_IMAGE}"

# -- Step 4: Build ------------------------------------------------------------
echo ""
echo "=== [4/7] Building image (linux/amd64) with pip: ${PIP_PACKAGES:-<none>} ==="
${RT} build --platform linux/amd64 \
    --build-arg PIP_PACKAGES="${PIP_PACKAGES}" \
    -t "${IMAGE_NAME}:${IMAGE_TAG}" "${ROOT}/docker" 2>&1 | tail -5
${RT} tag "${IMAGE_NAME}:${IMAGE_TAG}" "${FULL_IMAGE}"

# -- Step 5: Push -------------------------------------------------------------
echo ""
echo "=== [5/7] Pushing image to Snowflake registry ==="
DOCKER_CONFIG="${HOME}/.docker/config.json"
RESTORE_CREDS=false

if [[ "${RT}" == "podman" ]] && [[ -f "${DOCKER_CONFIG}" ]]; then
    if grep -q '"credsStore": "desktop"' "${DOCKER_CONFIG}" 2>/dev/null; then
        echo "    (patching credsStore for podman compatibility)"
        cp "${DOCKER_CONFIG}" "${DOCKER_CONFIG}.bak"
        RESTORE_CREDS=true
        sed -i '' 's/"credsStore": "desktop"/"credsStore": ""/' "${DOCKER_CONFIG}"
    fi
fi

snow spcs image-registry login -c "${SNOW_CONNECTION}" 2>&1 | sed 's/^/    /'

if [[ "${RT}" == "podman" ]]; then
    ${RT} push --authfile "${DOCKER_CONFIG}" "${FULL_IMAGE}" 2>&1 | tail -3
else
    ${RT} push "${FULL_IMAGE}" 2>&1 | tail -3
fi

if [[ "${RESTORE_CREDS}" == "true" ]]; then
    mv "${DOCKER_CONFIG}.bak" "${DOCKER_CONFIG}"
fi

# -- Step 6: Upload spec.yaml + create service + function ---------------------
echo ""
echo "=== [6/7] Uploading service spec and creating service/function ==="
SPEC_RENDERED=$(mktemp /tmp/spec_XXXX.yaml)
render "${ROOT}/docker/spec.yaml" > "${SPEC_RENDERED}"

run_sql_inline "CREATE OR REPLACE STAGE ${SF_DATABASE}.${SF_SCHEMA}.${SERVICE_NAME}_spec ENCRYPTION = (TYPE = 'SNOWFLAKE_SSE');"
run_sql_inline "PUT file://${SPEC_RENDERED} @${SF_DATABASE}.${SF_SCHEMA}.${SERVICE_NAME}_spec/ OVERWRITE=TRUE AUTO_COMPRESS=FALSE;"
rm -f "${SPEC_RENDERED}"

run_sql "${ROOT}/sql/01_setup.sql"

# -- Step 7: Wait for service READY + smoke test ------------------------------
echo ""
echo "=== [7/7] Waiting for service to become READY ==="
STATUS="UNKNOWN"
for i in $(seq 1 60); do
    RAW=$(snow sql -c "${SNOW_CONNECTION}" --format json \
        -q "SELECT SYSTEM\$GET_SERVICE_STATUS('${SF_DATABASE}.${SF_SCHEMA}.${SERVICE_NAME}') AS s" \
        2>/dev/null || true)
    STATUS=$(printf '%s' "${RAW}" | python3 -c "
import sys, json
try:
    rows = json.load(sys.stdin)
    payload = rows[0].get('S') or rows[0].get('s') or '[]'
    status = json.loads(payload)[0].get('status', 'UNKNOWN')
    print(status)
except Exception:
    print('UNKNOWN')
" 2>/dev/null || echo "UNKNOWN")
    if [[ "${STATUS}" == "READY" ]]; then
        echo "    Service is READY."
        break
    fi
    echo "    status=${STATUS} (${i}/60)... sleeping 5s"
    sleep 5
done

if [[ "${STATUS}" != "READY" ]]; then
    echo ""
    echo "WARNING: Service did not reach READY within ~5 minutes (last status: ${STATUS})."
    echo "Check with: SELECT SYSTEM\$GET_SERVICE_STATUS('${SF_DATABASE}.${SF_SCHEMA}.${SERVICE_NAME}');"
fi

# -- Smoke test --
if [[ -n "${SMOKE_TEST_SQL}" ]]; then
    echo ""
    echo "=== Smoke test ==="
    echo "    ${SMOKE_TEST_SQL}"
    snow sql -c "${SNOW_CONNECTION}" \
        -q "USE SCHEMA ${SF_DATABASE}.${SF_SCHEMA}; ${SMOKE_TEST_SQL}" \
        2>&1 | sed 's/^/    /' \
        || echo "    (smoke test failed; advisory only)"
fi

echo ""
echo "============================================="
echo "  DEPLOYED: ${SF_FUNCTION_NAME}(${SF_FUNCTION_ARGS})"
echo "============================================="
echo ""
echo "  Call it:"
echo "    USE SCHEMA ${SF_DATABASE}.${SF_SCHEMA};"
echo "    SELECT ${SF_FUNCTION_NAME}(...);"
echo ""
echo "  Monitor:"
echo "    SELECT SYSTEM\$GET_SERVICE_STATUS('${SF_DATABASE}.${SF_SCHEMA}.${SERVICE_NAME}');"
echo ""
echo "  Teardown:"
echo "    ./scripts/deploy.sh --cleanup           # keep warehouse"
echo "    ./scripts/deploy.sh --cleanup --deep    # also drop warehouse"
