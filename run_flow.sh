#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'

Usage: run_flow.sh -t <ACCESS_TOKEN> [options]

Options:
  -t TOKEN           Hackattic access token (required)
  -n NAME            Docker container name for Postgres (default: check-postgres)
  -i IMAGE           Docker image for Postgres (default: postgres:10
  -H HOST            DB host (default: localhost)
  -P PORT            DB port (default: 55432)
  -U USER            DB user (default: postgres)
  -d NAME            DB name (default: postgres)
  -W PASS            DB password (default: mypassword)
  -h                 Show this help
USAGE
}

TOKEN=""
DB_HOST="localhost"
DB_PORT=55432
DB_USER="postgres"
DB_NAME="postgres"
DB_PASSWORD="mypassword"
PG_CONTAINER_NAME="check-postgres"
PG_IMAGE="postgres:10"

while getopts ":t:n:i:H:P:U:d:W:h" opt; do
  case "$opt" in
    t) TOKEN="$OPTARG" ;;
    n) PG_CONTAINER_NAME="$OPTARG" ;;
    i) PG_IMAGE="$OPTARG" ;;
    H) DB_HOST="$OPTARG" ;;
    P) DB_PORT="$OPTARG" ;;
    U) DB_USER="$OPTARG" ;;
    d) DB_NAME="$OPTARG" ;;
    W) DB_PASSWORD="$OPTARG" ;;
    h) usage; exit 0 ;;
    :) echo "Option -$OPTARG requires an argument" >&2; usage; exit 1 ;;
    \?) echo "Unknown option -$OPTARG" >&2; usage; exit 1 ;;
  esac
done

if [[ -z "${TOKEN}" ]]; then
  echo "Error: -t <TOKEN> is required" >&2
  usage
  exit 1
fi

# Change to this script's directory
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "${SCRIPT_DIR}"

ensure_apt_update() {
  if [[ -z "${APT_UPDATED:-}" ]]; then
    echo "[setup] Updating apt package index"
    apt-get update -y
    APT_UPDATED=1
  fi
}

ensure_pkg() {
  local pkg="$1"
  ensure_apt_update
  echo "[setup] Installing package: ${pkg}"
  apt-get install -y "${pkg}"
}

# Ensure Docker
if ! command -v docker >/dev/null 2>&1; then
  echo "[setup] docker not found. Installing docker.io"
  ensure_pkg docker.io
fi

# Docker Postgres lifecycle (raw docker)
PG_WAS_RUNNING=0
PG_WAS_PRESENT=0
PG_CREATED_BY_SCRIPT=0

docker_pg_up() {
  local cid
  cid=$(docker ps -aq --filter "name=^/${PG_CONTAINER_NAME}$" || true)
  if [[ -n "$cid" ]]; then
    echo "[docker] Existing Postgres container '$PG_CONTAINER_NAME' found. Removing it to start from scratch."
    docker rm -f "$PG_CONTAINER_NAME" >/dev/null 2>&1 || true
  fi

  echo "[docker] Creating and starting Postgres container '$PG_CONTAINER_NAME' from image '$PG_IMAGE'"
  docker run -d \
    --name "$PG_CONTAINER_NAME" \
    -e POSTGRES_PASSWORD="$DB_PASSWORD" \
    -e POSTGRES_USER="$DB_USER" \
    -e POSTGRES_DB="$DB_NAME" \
    -p "$DB_PORT:5432" \
    --health-cmd='pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB"' \
    --health-interval=5s \
    --health-timeout=5s \
    --health-retries=30 \
    "$PG_IMAGE"
  PG_CREATED_BY_SCRIPT=1

  # Wait for health if available, otherwise use psql loop
  echo "[wait] Waiting for PostgreSQL to become healthy..."
  local attempts=0 max=60
  while (( attempts < max )); do
    attempts=$((attempts+1))
    # If health status is available
    local status
    status=$(docker inspect -f '{{.State.Health.Status}}' "$PG_CONTAINER_NAME" 2>/dev/null || echo "unknown")
    if [[ "$status" == "healthy" ]]; then
      echo "[wait] PostgreSQL is healthy. Attempt $attempts."
      return 0
    fi
    # Fallback to psql check
    if PGPASSWORD="$DB_PASSWORD" psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$DB_NAME" -w -v ON_ERROR_STOP=1 -c "SELECT 1;" >/dev/null 2>&1; then
      echo "[wait] PostgreSQL responded to psql Attempt $attempts."
      return 0
    fi
    sleep 2
  done
  echo "[wait] PostgreSQL did not become ready in time." >&2
  return 1
}

docker_pg_down() {
  echo "[docker] Removing Postgres container '$PG_CONTAINER_NAME'"
  docker rm -f "$PG_CONTAINER_NAME" >/dev/null 2>&1 || true
}

cleanup() {
  docker_pg_down
}
trap cleanup EXIT

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || { echo "Error: required command not found: $1" >&2; exit 1; }
}

# Ensure psql (PostgreSQL client)
if ! command -v psql >/dev/null 2>&1; then
  echo "[setup] psql not found. Installing postgresql-client"
  ensure_pkg postgresql-client
fi
# Ensure Python3 + pip3
if ! command -v python3 >/dev/null 2>&1; then
  echo "[setup] python3 not found. Installing python3"
  ensure_pkg python3
fi
if ! command -v pip3 >/dev/null 2>&1; then
  echo "[setup] pip3 not found. Installing python3-pip"
  ensure_pkg python3-pip
fi

# Use system python3/pip3 and install requirements (handle PEP 668)
PYTHON="python3"
PIP="pip3"
if [[ -f "requirements.txt" ]]; then
  echo "[setup] Installing Python requirements with system pip3"
  if ! ${PIP} install -r requirements.txt; then
    echo "[setup] Retrying with --break-system-packages due to externally managed environment"
    ${PIP} install --break-system-packages -r requirements.txt
  fi
else
  echo "[setup] requirements.txt not found; skipping Python dependency installation"
fi

export PGPASSWORD="${DB_PASSWORD}"

# Start/ensure Postgres container is up
docker_pg_up

# Run dump
echo "[step] Running dump.py with mode=dump"
"${PYTHON}" dump.py --mode dump --token "${TOKEN}"

# Restore
SQL_FILE="${SCRIPT_DIR}/dump.sql"
if [[ ! -f "${SQL_FILE}" ]]; then
  echo "Error: dump.sql not found at ${SQL_FILE}" >&2
  exit 1
fi

echo "[step] Restoring dump from ${SQL_FILE}"
psql -h "${DB_HOST}" -p "${DB_PORT}" -U "${DB_USER}" -d "${DB_NAME}" -v ON_ERROR_STOP=1 -f "${SQL_FILE}"

# Submit
echo "[step] Running dump.py with mode=submit"
"${PYTHON}" dump.py --mode submit --token "${TOKEN}"

echo "[done] Flow completed successfully."
