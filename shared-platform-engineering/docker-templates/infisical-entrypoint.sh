#!/bin/sh
# Copyright (c) 2026 Flisk Landscape contributors
# SPDX-License-Identifier: MIT
# =============================================================================
# 🔐 UNIVERSAL INFISICAL ENTRYPOINT - Zero-Code Secret Injection
# =============================================================================
# 
# This entrypoint wrapper injects secrets from Infisical WITHOUT modifying 
# any microservice code. The service thinks it's reading from process.env,
# but Infisical CLI has already populated those variables.
#
# How it works:
#   1. Detects SERVICE_NAME environment variable (set by Tiltfile)
#   2. Constructs Infisical secret path: /services/{SERVICE_NAME}
#   3. Authenticates using Machine Identity (Universal Auth)
#   4. Uses `infisical run` to fetch secrets and inject into process env
#   5. Executes the original command (bun, npm, node, etc.)
#
# Key Benefits:
#   - Zero refactoring: No SDK imports in microservices
#   - Dynamic pathing: Auto-discovers service-specific secrets
#   - Fallback support: Works without Infisical (for local dev)
#   - Prisma compatible: CLI commands also see injected secrets
#
# 🗃️ DATABASE VIRTUALIZATION (BigTech Pattern):
#   - Single PostgreSQL container with logical databases
#   - Entrypoint waits for database to be ready before starting app
#   - Saves ~80% RAM compared to 120 separate PostgreSQL containers
#
# 🎯 INVERSION OF CONTROL (Tilt as Single Source of Truth):
#   - TILT_DATABASE_URL: If set by Docker Compose/Tilt, ALWAYS wins over Infisical
#   - This ensures Tilt-created databases match application connections
#   - Solves the "hidden DB secret" paradox without modifying Infisical
#   - Precedence: TILT_DATABASE_URL > Infisical DATABASE_URL > Fallback
# =============================================================================

# 'local' is not POSIX, but this runs under Alpine's busybox sh where it is
# supported, and bash is not installed in every base image that uses this.
# shellcheck disable=SC3043
set -e

# Colors for terminal output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

log_info() {
  printf "${BLUE}[ENTRYPOINT]${NC} %s\n" "$1"
}

log_success() {
  printf "${GREEN}[ENTRYPOINT]${NC} %s\n" "$1"
}

log_warn() {
  printf "${YELLOW}[ENTRYPOINT]${NC} %s\n" "$1"
}

log_error() {
  printf "${RED}[ENTRYPOINT]${NC} %s\n" "$1"
}

log_db() {
  printf "${CYAN}[DATABASE]${NC} %s\n" "$1"
}

# =============================================================================
# CONFIGURATION
# =============================================================================

# Service name (auto-detected from container or fallback to env var)
SERVICE_NAME="${SERVICE_NAME:-unknown-service}"

# Infisical configuration
INFISICAL_SITE_URL="${INFISICAL_SITE_URL:-https://app.infisical.com}"
INFISICAL_ENV="${INFISICAL_ENV:-dev}"
INFISICAL_SECRET_PATH="${INFISICAL_SECRET_PATH:-/services/${SERVICE_NAME}}"

# Check if Infisical is enabled (can be disabled for local dev)
INFISICAL_ENABLED="${INFISICAL_ENABLED:-true}"

# Database connectivity settings
DB_WAIT_TIMEOUT="${DB_WAIT_TIMEOUT:-60}"
DB_WAIT_INTERVAL="${DB_WAIT_INTERVAL:-2}"

# =============================================================================
# 🎯 INVERSION OF CONTROL - Tilt as Single Source of Truth
# =============================================================================
# 
# Problem: Tilt creates databases but doesn't know what Infisical contains.
#          This causes DATABASE_URL mismatch (e.g., flisk_project_staff vs staff_db_prod)
#
# Solution: TILT_* prefixed variables ALWAYS override Infisical secrets
#           Tilt sets TILT_DATABASE_URL → we export it as DATABASE_URL BEFORE infisical run
#
# Variables that can be overridden by Tilt:
#   - TILT_DATABASE_URL → DATABASE_URL
#   - TILT_NATS_URL → NATS_URL
#   - TILT_REDIS_URL → REDIS_URL
#   - TILT_* → * (generic pattern)
# =============================================================================

  # List of critical variables that Tilt can override
TILT_OVERRIDE_VARS="DATABASE_URL NATS_URL REDIS_URL DB_HOST DB_PORT DB_NAME DB_USER DB_PASSWORD"

# Track overrides for logging
TILT_OVERRIDES_APPLIED=0

apply_tilt_overrides() {
  log_info "🎯 Checking for Tilt IoC overrides..."
  local overrides_applied=0
  
  for var_name in $TILT_OVERRIDE_VARS; do
    tilt_var="TILT_${var_name}"
    tilt_value=$(printenv "$tilt_var" 2>/dev/null || true)
    
    if [ -n "$tilt_value" ]; then
      log_success "   ✓ TILT_${var_name} overrides ${var_name}"
      export "${var_name}=${tilt_value}"
      overrides_applied=$((overrides_applied + 1))
      TILT_OVERRIDES_APPLIED=$overrides_applied
    fi
  done
  
  if [ $overrides_applied -eq 0 ]; then
    log_info "   No Tilt overrides found - using Infisical/defaults"
  else
    log_success "   🎯 Applied ${overrides_applied} Tilt override(s) - Tilt is SSOT!"
  fi
}

# =============================================================================
# DATABASE VIRTUALIZATION FUNCTIONS (BigTech Pattern)
# =============================================================================
# Single PostgreSQL container with logical databases per service
# Saves ~80% RAM on Mac M1/M2 compared to 120 separate containers

wait_for_postgres() {
  local db_host="$1"
  local db_port="$2"
  local db_name="$3"
  local timeout="${DB_WAIT_TIMEOUT}"
  local interval="${DB_WAIT_INTERVAL}"
  local elapsed=0
  
  log_db "🗃️ Waiting for PostgreSQL: ${db_host}:${db_port}/${db_name}"
  log_db "⏱️ Timeout: ${timeout}s, Check interval: ${interval}s"
  
  while [ $elapsed -lt $timeout ]; do
    # TCP check first (port availability)
    if nc -z "${db_host}" "${db_port}" 2>/dev/null; then
      log_db "✓ PostgreSQL port ${db_port} is open"
      
      # If we have psql, do a deeper health check
      if command -v psql >/dev/null 2>&1; then
        if PGPASSWORD="${db_password:-}" psql -h "${db_host}" -p "${db_port}" -U "${db_user:-flisk_project}" -d "${db_name}" -c "SELECT 1" >/dev/null 2>&1; then
          log_success "✅ Database ${db_name} is ready!"
          return 0
        fi
      else
        # No psql available, trust TCP check
        log_success "✅ PostgreSQL is reachable (TCP check passed)"
        return 0
      fi
    fi
    
    log_db "⏳ Waiting... (${elapsed}/${timeout}s)"
    sleep $interval
    elapsed=$((elapsed + interval))
  done
  
  log_warn "⚠️ Database connection timeout after ${timeout}s - proceeding anyway"
  return 1
}

parse_database_url() {
  # Parse DATABASE_URL: postgresql://user:password@host:port/dbname
  local url="$1"
  
  # Extract components using sed
  db_user=$(echo "$url" | sed -n 's|.*://\([^:]*\):.*|\1|p')
  db_password=$(echo "$url" | sed -n 's|.*://[^:]*:\([^@]*\)@.*|\1|p')
  db_host=$(echo "$url" | sed -n 's|.*@\([^:]*\):.*|\1|p')
  db_port=$(echo "$url" | sed -n 's|.*:\([0-9]*\)/.*|\1|p')
  db_name=$(echo "$url" | sed -n 's|.*/\([^?]*\).*|\1|p')
  
  # Export for use in other functions
  export DB_USER="${db_user}"
  export DB_PASSWORD="${db_password}"
  export DB_HOST="${db_host}"
  export DB_PORT="${db_port}"
  export DB_NAME="${db_name}"
}

# =============================================================================
# INFISICAL VALIDATION
# =============================================================================

validate_infisical_config() {
  local missing=""
  
  if [ -z "$INFISICAL_CLIENT_ID" ]; then
    missing="${missing}INFISICAL_CLIENT_ID "
  fi
  
  if [ -z "$INFISICAL_CLIENT_SECRET" ]; then
    missing="${missing}INFISICAL_CLIENT_SECRET "
  fi
  
  if [ -z "$INFISICAL_PROJECT_ID" ]; then
    missing="${missing}INFISICAL_PROJECT_ID "
  fi
  
  if [ -n "$missing" ]; then
    log_warn "Missing Infisical config: ${missing}"
    return 1
  fi
  
  return 0
}

# =============================================================================
# DATABASE CONNECTIVITY VALIDATION (Unified for Database Virtualization)
# =============================================================================

validate_database_connectivity() {
  # Extract database info from DATABASE_URL if available
  if [ -n "$DATABASE_URL" ]; then
    parse_database_url "$DATABASE_URL"
    
    log_info "🗃️ Database Virtualization Check:"
    log_info "   Host: ${DB_HOST:-unknown}"
    log_info "   Port: ${DB_PORT:-5432}"
    log_info "   Database: ${DB_NAME:-unknown}"
    log_info "   Service: ${SERVICE_NAME}"
    
    # Wait for PostgreSQL to be ready
    wait_for_postgres "${DB_HOST}" "${DB_PORT:-5432}" "${DB_NAME}"
  else
    log_warn "DATABASE_URL not set - skipping database connectivity check"
  fi
}

# =============================================================================
# 📦 PRISMA AUTO-MIGRATION (Architect Level - Uber Pattern)
# =============================================================================
# 
# Detects Prisma schema and runs migrations DIRECTLY without relying on 
# package.json scripts. This removes human error dependency and ensures
# migrations always run regardless of script configuration.
#
# Benefits:
#   - No dependency on package.json "db:migrate" script existing
#   - Consistent migration behavior across all services
#   - Self-healing: works even if package.json is misconfigured
# =============================================================================

AUTO_MIGRATE="${AUTO_MIGRATE:-true}"

run_prisma_migrations() {
  # Skip if auto-migrate is disabled
  if [ "$AUTO_MIGRATE" = "false" ] || [ "$AUTO_MIGRATE" = "0" ]; then
    log_info "📦 Auto-migration disabled (AUTO_MIGRATE=false)"
    return 0
  fi
  
  # Check for Prisma schema in common locations
  local prisma_schema=""
  if [ -f "./prisma/schema.prisma" ]; then
    prisma_schema="./prisma/schema.prisma"
  elif [ -f "./prisma/schema/schema.prisma" ]; then
    prisma_schema="./prisma/schema/schema.prisma"
  elif [ -f "./schema.prisma" ]; then
    prisma_schema="./schema.prisma"
  fi
  
  if [ -n "$prisma_schema" ]; then
    log_info "📦 Prisma schema found: ${prisma_schema}"
    
    # Auto-resolve failed migrations (P3009) before deploying new ones.
    # In dev/local environments, stale failed records in _prisma_migrations
    # block all subsequent deploys. Resolve them automatically.
    if [ -n "$DATABASE_URL" ]; then
      local deploy_output
      deploy_output=$(bunx prisma migrate deploy 2>&1) || true
      if echo "$deploy_output" | grep -q "P3009"; then
        log_warn "🔧 P3009: Found failed migration(s) — auto-resolving..."
        # Extract migration name(s) from "The `<name>` migration ... failed" lines
        echo "$deploy_output" | sed -n 's/.*The `\([^`]*\)` migration .* failed.*/\1/p' | while IFS= read -r migration_name; do
          log_info "   Rolling back: ${migration_name}"
          bunx prisma migrate resolve --rolled-back "$migration_name" 2>&1 || true
        done
        # Retry deploy after resolving failed migrations
        log_info "📦 Retrying database migrations..."
        if bunx prisma migrate deploy 2>&1; then
          log_success "✅ Database migrations completed successfully (after auto-resolve)"
        else
          log_warn "⚠️ Migration still failed after auto-resolve"
        fi
      elif echo "$deploy_output" | grep -q "applied successfully"; then
        log_success "✅ Database migrations completed successfully"
      else
        # No P3009 and no success — could be "already in sync" or other info
        echo "$deploy_output"
        log_info "📦 Migration deploy completed (check output above)"
      fi
    else
      log_warn "📦 DATABASE_URL not set — skipping migration deploy"
    fi
  else
    log_info "📦 No Prisma schema found - skipping auto-migration"
  fi
}
    
# =============================================================================
# SAFE SECRET LOADING (NO EVAL, POSIX SH COMPATIBLE)
# =============================================================================

# Validate a POSIX environment variable name without invoking eval. Names starting with _fi_ are reserved.
is_valid_env_key() {
  case "$1" in
    ""|[0-9]*|*[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_]*)
      return 1
      ;;
    _fi_*)
      # Reserved: the loader keeps its own state in _fi_* shell variables. An imported secret with such a
      # name would overwrite that state (dash scopes `local` dynamically), so it is skipped like any bad name.
      return 1
      ;;
    *)
      return 0
      ;;
  esac
}

# Export KEY=VALUE only when KEY is not already set (preserving TILT_* overrides).
export_secret_if_unset() {
  local _fi_key="$1"
  local _fi_value="$2"
  local _fi_current_val
  _fi_current_val=$(printenv "$_fi_key" 2>/dev/null || true)
  if [ -z "$_fi_current_val" ]; then
    export "${_fi_key}=${_fi_value}"
    _fi_secrets_exported=$((_fi_secrets_exported + 1))
  fi
}

# Remove the temporary plaintext secrets file if it still exists.
cleanup_temp_secrets() {
  if [ -n "${_fi_temp_secrets:-}" ]; then
    rm -f "$_fi_temp_secrets"
    _fi_temp_secrets=""
  fi
}

# Every shell variable here is _fi_-prefixed so an imported secret named like one (line, key, in_pem, temp_secrets...)
# cannot overwrite the loader state or the path that cleanup deletes.
# Parse KEY=VALUE output from `infisical secrets --plain` without eval.
# Skips blank lines, lines without '=', and keys that are not valid identifiers.
# Reassembles multi-line PEM blocks (-----BEGIN ...----- through -----END ...-----).
load_infisical_secrets_file() {
  local _fi_secrets_file="$1"
  local _fi_in_pem=0
  local _fi_pem_key=""
  local _fi_pem_val=""
  local _fi_newline="
"
  local _fi_line _fi_key _fi_value
  _fi_secrets_exported=0
  [ -s "$_fi_secrets_file" ] || return 0

  while IFS= read -r _fi_line || [ -n "$_fi_line" ]; do
    if [ "$_fi_in_pem" -eq 1 ]; then
      _fi_pem_val="${_fi_pem_val}${_fi_newline}${_fi_line}"
      case "$_fi_line" in
        "-----END "*"-----")
          export_secret_if_unset "$_fi_pem_key" "$_fi_pem_val"
          _fi_in_pem=0
          _fi_pem_key=""
          _fi_pem_val=""
          ;;
      esac
      continue
    fi

    [ -z "$_fi_line" ] && continue

    case "$_fi_line" in
      *=*) ;;
      *) continue ;;
    esac

    _fi_key="${_fi_line%%=*}"
    _fi_value="${_fi_line#*=}"

    if ! is_valid_env_key "$_fi_key"; then
      log_warn "Skipping secret with invalid variable name"
      continue
    fi

    case "$_fi_value" in
      "-----BEGIN "*"-----"*"-----END "*"-----"*)
        ;;
      "-----BEGIN "*"-----")
        _fi_in_pem=1
        _fi_pem_key="$_fi_key"
        _fi_pem_val="$_fi_value"
        continue
        ;;
    esac

    export_secret_if_unset "$_fi_key" "$_fi_value"
  done < "$_fi_secrets_file"

  if [ "$_fi_in_pem" -eq 1 ] && [ -n "$_fi_pem_key" ]; then
    export_secret_if_unset "$_fi_pem_key" "$_fi_pem_val"
  fi
}

# =============================================================================
# MAIN EXECUTION
# =============================================================================

main() {
  log_info "═══════════════════════════════════════════════════"
  log_info "🚀 Starting service: ${SERVICE_NAME}"
  log_info "🌍 Environment: ${INFISICAL_ENV}"
  log_info "🔐 Secret path: ${INFISICAL_SECRET_PATH}"
  log_info "🗃️ Database Virtualization: ENABLED (BigTech Pattern)"
  log_info "🎯 Tilt IoC: ENABLED (Single Source of Truth)"
  log_info "═══════════════════════════════════════════════════"
  
  # 🎯 CRITICAL: Apply Tilt overrides FIRST (before anything else)
  # This ensures TILT_DATABASE_URL becomes DATABASE_URL BEFORE:
  # 1. validate_database_connectivity() uses it
  # 2. infisical run potentially overwrites it
  apply_tilt_overrides
  
  # Check if Infisical is disabled
  if [ "$INFISICAL_ENABLED" = "false" ] || [ "$INFISICAL_ENABLED" = "0" ]; then
    log_warn "Infisical disabled - using direct environment variables"
    validate_database_connectivity
    run_prisma_migrations
    exec "$@"
  fi
  
  # Check if infisical CLI is available
  if ! command -v infisical >/dev/null 2>&1; then
    log_warn "Infisical CLI not found - using direct environment variables"
    validate_database_connectivity
    run_prisma_migrations
    exec "$@"
  fi
  
  # Validate Infisical configuration
  if ! validate_infisical_config; then
    log_warn "Infisical not configured - falling back to environment variables"
    validate_database_connectivity
    run_prisma_migrations
    exec "$@"
  fi
  
  log_success "Infisical configured ✓"
  
  # Authenticate with Machine Identity (Universal Auth)
  # This is NON-INTERACTIVE - uses client ID/secret from env vars
  log_info "Authenticating with Machine Identity..."
  
  if ! infisical login --method=universal-auth \
    --client-id="$INFISICAL_CLIENT_ID" \
    --client-secret="$INFISICAL_CLIENT_SECRET" \
    --domain="$INFISICAL_SITE_URL" \
    --silent 2>/dev/null; then
    log_warn "Machine Identity auth failed - falling back to environment variables"
    validate_database_connectivity
    run_prisma_migrations
    exec "$@"
  fi
  
  log_success "Authenticated ✓"
  
  # Validate database connectivity BEFORE starting the app
  # This ensures the shared PostgreSQL is ready (Database Virtualization pattern)
  validate_database_connectivity
  
  # 📦 PRISMA AUTO-MIGRATION with Infisical context
  # Run migrations INSIDE infisical run so DATABASE_URL from secrets is available
  # Includes P3009 auto-resolve: marks stale failed migrations as rolled-back
  log_info "📦 Running Prisma migrations with Infisical secrets..."
  infisical run \
    --domain="$INFISICAL_SITE_URL" \
    --projectId="$INFISICAL_PROJECT_ID" \
    --env="$INFISICAL_ENV" \
    --path="$INFISICAL_SECRET_PATH" \
    --expand=false \
    --silent \
    -- sh -c '
      if [ -f "./prisma/schema.prisma" ] || [ -f "./prisma/schema/schema.prisma" ]; then
        output=$(bunx prisma migrate deploy 2>&1) || true
        if echo "$output" | grep -q "P3009"; then
          echo "[ENTRYPOINT] 🔧 P3009: Auto-resolving failed migration(s)..."
          echo "$output" | sed -n "s/.*The \`\([^\`]*\)\` migration .* failed.*/\1/p" | while IFS= read -r mig; do
            echo "[ENTRYPOINT]    Rolling back: $mig"
            bunx prisma migrate resolve --rolled-back "$mig" 2>&1 || true
          done
          echo "[ENTRYPOINT] 📦 Retrying migrations..."
          bunx prisma migrate deploy 2>&1 || echo "[ENTRYPOINT] ⚠️ Migration still failed after auto-resolve"
        else
          echo "$output"
        fi
      fi
    ' || true
  
  # Execute with Infisical secret injection
  # 🎯 CRITICAL FIX: Instead of using `infisical run` (which always overwrites existing env vars),
  # we fetch secrets and only export vars that aren't already set. This preserves TILT_* overrides.
  # Precedence: TILT_* > Infisical > Defaults
  
  log_info "Fetching secrets from Infisical..."
  
  # Fetch secrets in plain format (KEY=VALUE per line)
  # Use a temporary file and remove it before exec (EXIT traps do not fire across exec)
  # A signal must stop the startup after cleanup: a trap action that only removes the file would return and let the
  # entrypoint continue to exec without the fetched secrets.
  # Install the traps BEFORE mktemp creates the file: a signal that lands between creation and trap installation kills
  # the shell with the default action and leaks the plaintext file (the CI dash flake). With the traps first, dash
  # defers the pending signal until mktemp returns, so cleanup runs with the path known and the startup exits 143.
  trap cleanup_temp_secrets EXIT
  trap 'cleanup_temp_secrets; exit 130' INT
  trap 'cleanup_temp_secrets; exit 143' TERM
  _fi_temp_secrets=$(mktemp)

  infisical secrets \
    --domain="$INFISICAL_SITE_URL" \
    --projectId="$INFISICAL_PROJECT_ID" \
    --env="$INFISICAL_ENV" \
    --path="$INFISICAL_SECRET_PATH" \
    --expand=false \
    --plain \
    --silent > "$_fi_temp_secrets" 2>/dev/null || true

  # Only export secrets that aren't already set in the environment
  # This preserves TILT_DATABASE_URL -> DATABASE_URL override
  load_infisical_secrets_file "$_fi_temp_secrets"
  cleanup_temp_secrets
  trap - EXIT INT TERM

  log_success "Injected ${_fi_secrets_exported} secret(s) from Infisical (preserving ${TILT_OVERRIDES_APPLIED} TILT override(s))"
  log_info "🎯 Final DATABASE_URL: ${DATABASE_URL:-not-set}"
  log_success "🎉 Service ${SERVICE_NAME} starting with Database Virtualization!"

  exec "$@"
}

# Handle the case where no command is provided
if [ $# -eq 0 ]; then
  log_error "No command provided"
  log_info "Usage: /entrypoint.sh <command> [args...]"
  log_info "Example: /entrypoint.sh bun run src/index.ts"
  exit 1
fi

main "$@"
