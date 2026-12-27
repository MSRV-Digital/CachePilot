#!/usr/bin/env bash
#
# CachePilot - Apply the corrected Docker config to existing tenants
#
# Older versions wrote wrong ports and a wrong health check for tenants with
# RedisInsight. This rewrites docker-compose.yml and recreates only the redis
# container. RedisInsight and nginx keep running on their current images.
#
# It also applies the faster network settings to redis.conf: one IO thread,
# because several of them compete for the same cores, and a longer idle timeout,
# so that persistent connections stay open.
#
# Usage: migrate-compose-v2.sh [--reissue-cert] <tenant> [tenant...]
#   --reissue-cert  also issue a certificate that lists the internal IP
#
# Data is saved first. The script stops before changing anything if saving
# fails, and puts the old config back if the new container does not come up.
#

set -euo pipefail

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB_DIR="${BASE_DIR}/cli/lib"
export LIB_DIR

source "${LIB_DIR}/common.sh"
source "${LIB_DIR}/docker.sh"
source "${LIB_DIR}/certs.sh"

reissue_cert=false
if [[ "${1:-}" == "--reissue-cert" ]]; then
    reissue_cert=true
    shift
fi

[[ $# -ge 1 ]] || error "Usage: migrate-compose-v2.sh [--reissue-cert] <tenant> [tenant...]"

update_redis_conf() {
    sed -i -e '/^# IO Threading/d' -e '/^io-threads/d' -e 's/^timeout 60$/timeout 3600/' "$1"
}

migrate_tenant() {
    local tenant="$1"
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    local compose="${tenant_dir}/docker-compose.yml"
    local saved_compose="${compose}.pre-migration"
    local conf="${tenant_dir}/redis.conf"
    local saved_conf="${conf}.pre-migration"
    local saved_dump="${tenant_dir}/dump.pre-migration.rdb"
    
    require_tenant "$tenant"
    
    if ! tenant_running "$tenant"; then
        write_tenant_compose "$tenant"
        update_redis_conf "$conf"
        log "Tenant is stopped, config rewritten: $tenant"
        return 0
    fi
    
    local keys_before
    keys_before="$(redis_exec "$tenant" DBSIZE)"
    
    snapshot_tenant "$tenant" || error "Could not save data, nothing was changed: $tenant"
    cp -p "${tenant_dir}/data/dump.rdb" "$saved_dump"
    cp -p "$compose" "$saved_compose"
    cp -p "$conf" "$saved_conf"
    
    write_tenant_compose "$tenant"
    update_redis_conf "$conf"
    if [[ "$reissue_cert" == "true" ]]; then
        generate_tenant_cert "$tenant"
    fi
    
    if ! recreate_container "$tenant" --no-deps redis; then
        warn "New container failed, restoring old config: $tenant"
        cp -p "$saved_compose" "$compose"
        cp -p "$saved_conf" "$conf"
        (cd "$tenant_dir" && docker-compose up -d --force-recreate --no-deps redis)
        wait_healthy "$tenant" && discard_snapshot "$tenant"
        error "Migration failed: $tenant. Data copy kept at $saved_dump"
    fi
    
    # Either count is enough. DBSIZE alone reports expired keys as lost, and the
    # log leaves out what a persistent tenant loads from its append-only file.
    local loaded keys_after minimum=$((keys_before * 99 / 100))
    keys_after="$(redis_exec "$tenant" DBSIZE)"
    loaded="$(docker logs "redis-${tenant}" 2>&1 \
        | sed -n 's/.*keys loaded: \([0-9]*\), keys expired: \([0-9]*\).*/\1 + \2/p' | tail -1)"
    if [[ $((${loaded:-0})) -lt $minimum && "$keys_after" -lt $minimum ]]; then
        warn "Only $keys_after of $keys_before keys came back: $tenant. Data copy kept at $saved_dump"
        return 1
    fi
    
    rm -f "$saved_dump" "$saved_compose" "$saved_conf"
    success "Migrated $tenant: $keys_before keys before, $keys_after after"
}

for tenant in "$@"; do
    migrate_tenant "$tenant"
done
