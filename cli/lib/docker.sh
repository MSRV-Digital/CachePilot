#!/usr/bin/env bash
#
# CachePilot - Docker Container Management Library
#
# Manages Docker Compose configurations, container lifecycle, and health checks
# for Redis instances with TLS support and resource limits.
#
# Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
# Company: MSRV Digital
# Version: 2.1.2-Beta
# License: MIT
# Repository: https://github.com/MSRV-Digital/CachePilot
#
# Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
#

# Writes docker-compose.yml. This is the only place that decides ports and the
# health check, so RedisInsight can never get a different network setup.
create_docker_compose() {
    local tenant="$1"
    local port_tls="$2"
    local password="$3"
    local maxmemory="${4:-256}"
    local docker_limit="${5:-512}"
    local security_mode="${6:-tls-only}"
    local port_plain="${7:-}"
    local insight_port="${8:-0}"
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    
    local bind_ip="${INTERNAL_IP}"
    if [[ "${bind_ip}" == "localhost" ]]; then
        bind_ip="127.0.0.1"
    fi
    
    # Build port mappings based on security mode
    local port_mappings=""
    case "$security_mode" in
        "tls-only")
            # TLS only: Map external TLS port to internal TLS port (6380)
            port_mappings="      - \"${bind_ip}:${port_tls}:6380\""
            ;;
        "dual-mode")
            # Both modes: Map both ports
            port_mappings="      - \"${bind_ip}:${port_tls}:6380\"
      - \"${bind_ip}:${port_plain}:6379\""
            ;;
        "plain-only")
            # Plain-Text only: Map external plain port to internal plain port (6379)
            port_mappings="      - \"${bind_ip}:${port_plain}:6379\""
            ;;
    esac
    
    # Build health check command based on security mode
    local healthcheck_cmd=""
    case "$security_mode" in
        "tls-only"|"dual-mode")
            # Connect to TLS port 6380
            healthcheck_cmd='["CMD", "redis-cli", "-p", "6380", "--tls", "--cacert", "/certs/ca.crt", "--cert", "/certs/redis.crt", "--key", "/certs/redis.key", "-a", "'"${password}"'", "PING"]'
            ;;
        "plain-only")
            # Plain-Text only: Connect to plain port 6379 (no TLS)
            healthcheck_cmd='["CMD", "redis-cli", "-p", "6379", "-a", "'"${password}"'", "PING"]'
            ;;
    esac
    
    cat > "${tenant_dir}/docker-compose.yml" << EOF

services:
  redis:
    image: redis:7-alpine
    container_name: redis-${tenant}
    restart: unless-stopped
    ports:
${port_mappings}
    volumes:
      - ./data:/data
      - ./certs:/certs:ro
      - ./redis.conf:/usr/local/etc/redis/redis.conf:ro
    command: redis-server /usr/local/etc/redis/redis.conf
    networks:
      - cachepilot-net
    mem_limit: ${docker_limit}m
    # Containers do not inherit this from the host. Without it, a connection that
    # paused sends large replies slowly again.
    sysctls:
      net.ipv4.tcp_slow_start_after_idle: 0
    healthcheck:
      test: ${healthcheck_cmd}
      interval: 10s
      timeout: 3s
      retries: 3
      start_period: 10s
EOF
    
    if [[ "$insight_port" != "0" ]]; then
        compose_insight_services "$tenant" "$password" "$security_mode" "$insight_port" "$bind_ip" \
            >> "${tenant_dir}/docker-compose.yml"
    fi
    
    cat >> "${tenant_dir}/docker-compose.yml" << EOF

networks:
  cachepilot-net:
    external: true
EOF
}

# Prints the RedisInsight and nginx services for docker-compose.yml.
compose_insight_services() {
    local tenant="$1"
    local password="$2"
    local security_mode="$3"
    local insight_port="$4"
    local bind_ip="$5"
    
    local public_ip="${PUBLIC_IP}"
    if [[ "${public_ip}" == "localhost" ]]; then
        public_ip="127.0.0.1"
    fi
    
    local redisinsight_env="      - RITRUSTEDORIGINS=https://${SERVER_URL}:${insight_port}
      - RI_REDIS_HOST=redis-${tenant}
      - RI_REDIS_ALIAS=${tenant}
      - RI_REDIS_PASSWORD=${password}"
    
    if [[ "$security_mode" == "plain-only" ]]; then
        redisinsight_env+="
      - RI_REDIS_PORT=6379"
    else
        redisinsight_env+="
      - RI_REDIS_PORT=6380
      - RI_REDIS_TLS=true
      - RI_REDIS_TLS_CA_PATH=/certs/ca.crt
      - RI_REDIS_TLS_CERT_PATH=/certs/redis.crt
      - RI_REDIS_TLS_KEY_PATH=/certs/redis.key"
    fi
    
    cat << EOF

  redisinsight:
    image: redis/redisinsight:latest
    container_name: redisinsight-${tenant}
    restart: unless-stopped
    user: "1000:1000"
    volumes:
      - ./redisinsight-data:/data
      - ./certs:/certs:ro
    networks:
      - cachepilot-net
    depends_on:
      - redis
    environment:
${redisinsight_env}

  nginx:
    image: nginx:alpine
    container_name: nginx-${tenant}
    restart: unless-stopped
    ports:
      - "${public_ip}:${insight_port}:443"
      - "${bind_ip}:${insight_port}:443"
    volumes:
      - ./nginx/nginx.conf:/etc/nginx/nginx.conf:ro
      - ./nginx/ssl:/etc/nginx/ssl:ro
      - ./nginx/.htpasswd:/etc/nginx/.htpasswd:ro
    networks:
      - cachepilot-net
    depends_on:
      - redisinsight
EOF
}

# Rewrites docker-compose.yml from the values in config.env.
write_tenant_compose() {
    local tenant="$1"
    
    load_tenant "$tenant"
    
    create_docker_compose "$tenant" "${PORT_TLS:-${PORT:-}}" "$PASSWORD" "$MAXMEMORY" \
        "$DOCKER_LIMIT" "${SECURITY_MODE:-tls-only}" "${PORT_PLAIN:-}" "${INSIGHT_PORT:-0}"
}

create_redis_config() {
    local tenant="$1"
    local password="$2"
    local maxmemory="$3"
    local security_mode="${4:-tls-only}"
    local persistence_mode="${5:-memory-only}"
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    
    # Generate redis.conf based on security mode
    case "$security_mode" in
        "tls-only")
            # TLS only: Disable plain-text, enable TLS on internal port 6380
            cat > "${tenant_dir}/redis.conf" << EOF
# CachePilot Redis Configuration - TLS Only Mode
# Security Mode: tls-only (default, most secure)
bind 0.0.0.0

# Plain-Text port disabled for security
port 0

# Password authentication required
requirepass ${password}

# TLS Configuration (internal container port 6380)
tls-port 6380
tls-cert-file /certs/redis.crt
tls-key-file /certs/redis.key
tls-ca-cert-file /certs/ca.crt
tls-auth-clients optional
tls-protocols "TLSv1.2 TLSv1.3"
tls-ciphers DEFAULT:@SECLEVEL=1
tls-prefer-server-ciphers yes
EOF
            ;;
        "dual-mode")
            # Both modes: Enable both plain-text (6379) and TLS (6380)
            cat > "${tenant_dir}/redis.conf" << EOF
# CachePilot Redis Configuration - Dual Mode
# Security Mode: dual-mode (both TLS and Plain-Text available)
bind 0.0.0.0

# Plain-Text port enabled (internal container port 6379)
port 6379

# Password authentication required for both modes
requirepass ${password}

# TLS Configuration (internal container port 6380)
tls-port 6380
tls-cert-file /certs/redis.crt
tls-key-file /certs/redis.key
tls-ca-cert-file /certs/ca.crt
tls-auth-clients optional
tls-protocols "TLSv1.2 TLSv1.3"
tls-ciphers DEFAULT:@SECLEVEL=1
tls-prefer-server-ciphers yes
EOF
            ;;
        "plain-only")
            # Plain-Text only: Disable TLS, use password authentication
            cat > "${tenant_dir}/redis.conf" << EOF
# CachePilot Redis Configuration - Plain-Text Only Mode
# Security Mode: plain-only (simplified, password authentication only)
# WARNING: This mode does not use TLS encryption
bind 0.0.0.0

# Plain-Text port enabled (internal container port 6379)
port 6379

# TLS disabled
tls-port 0

# Password authentication required
requirepass ${password}
EOF
            ;;
    esac
    
    # Add common configuration (applies to all modes)
    cat >> "${tenant_dir}/redis.conf" << EOF

# Memory Management
maxmemory ${maxmemory}mb
maxmemory-policy allkeys-lru
EOF
    
    # Add persistence configuration based on mode
    if [[ "$persistence_mode" == "memory-only" ]]; then
        cat >> "${tenant_dir}/redis.conf" << EOF

# Persistence Configuration: MEMORY-ONLY MODE
# All disk writes disabled for maximum performance (1-5ms latency)
# Data will be lost on restart - use on-demand backups if needed
save ""
appendonly no
EOF
    else
        cat >> "${tenant_dir}/redis.conf" << EOF

# Persistence Configuration: PERSISTENT MODE
# Traditional RDB snapshots + AOF for data durability
save 900 1
save 300 10
save 60 10000

dir /data
dbfilename dump.rdb
rdbcompression yes

appendonly yes
appendfilename "appendonly.aof"
appendfsync everysec
EOF
    fi
    
    cat >> "${tenant_dir}/redis.conf" << EOF

# Security: Disable dangerous commands
rename-command KEYS ""
rename-command CONFIG ""
rename-command SHUTDOWN ""
rename-command BGSAVE ""
rename-command BGREWRITEAOF ""
rename-command DEBUG ""

# Slow Log
slowlog-log-slower-than 10000
slowlog-max-len 128

# Network Performance Optimizations
tcp-backlog 511
timeout 3600
tcp-keepalive 30

# Client Connection Limits and Buffers
maxclients 10000
client-output-buffer-limit normal 0 0 0
client-output-buffer-limit replica 256mb 64mb 60
client-output-buffer-limit pubsub 32mb 8mb 60

# Latency Monitoring
latency-monitor-threshold 100
EOF
}

# Prints the last value of a key in config.env without touching shell variables.
tenant_value() {
    grep "^$2=" "${TENANTS_DIR}/$1/config.env" | tail -1 | cut -d= -f2-
}

tenant_running() {
    # Not "docker ps | grep -q": grep stops at the first match, and with pipefail the
    # broken pipe then counts as "not running"
    grep -qx "redis-$1" <<< "$(docker ps --format '{{.Names}}')"
}

# Runs redis-cli inside the tenant container, using the port of its mode. Set
# REDIS_TIMEOUT for quick reads, so one hanging tenant cannot block the others.
redis_exec() {
    local tenant="$1"
    shift
    
    local args=(-p 6380 --tls --cacert /certs/ca.crt --cert /certs/redis.crt --key /certs/redis.key)
    if [[ "$(tenant_value "$tenant" SECURITY_MODE)" == "plain-only" ]]; then
        args=(-p 6379)
    fi
    
    REDISCLI_AUTH="$(tenant_value "$tenant" PASSWORD)" \
        ${REDIS_TIMEOUT:+timeout "$REDIS_TIMEOUT"} docker exec -e REDISCLI_AUTH "redis-${tenant}" redis-cli "${args[@]}" "$@"
}

# Reads Redis INFO into the array INFO. Fails if the tenant does not answer.
declare -A INFO=()
read_redis_info() {
    local key value
    INFO=()
    while IFS=: read -r key value; do
        [[ -z "$key" || "$key" == \#* || "$key" == $'\r' ]] || INFO[$key]="${value%$'\r'}"
    done < <(REDIS_TIMEOUT=5 redis_exec "$1" INFO 2>/dev/null)
    
    [[ -n "${INFO[used_memory]:-}" ]] || return 1
    INFO[keys]=0
    [[ ! "${INFO[db0]:-}" =~ ^keys=([0-9]+) ]] || INFO[keys]="${BASH_REMATCH[1]}"
}

# Writes the data of a running tenant to data/dump.rdb. Redis loads that file at
# start, so memory-only tenants keep their data across a recreate.
snapshot_tenant() {
    local tenant="$1"
    
    tenant_running "$tenant" || return 0
    
    local output
    output="$(redis_exec "$tenant" SAVE 2>&1)" || true
    if [[ "$output" != *OK* ]] || [[ ! -s "${TENANTS_DIR}/${tenant}/data/dump.rdb" ]]; then
        warn "Could not save data of tenant: $tenant"
        return 1
    fi
}

# Like snapshot_tenant, but the tenant keeps answering: Redis sends the data from
# a forked process, while SAVE blocks every client until the file is written.
export_tenant() {
    local tenant="$1"
    local data="${TENANTS_DIR}/${tenant}/data"
    local output
    
    tenant_running "$tenant" || return 0
    
    if ! output="$(redis_exec "$tenant" --rdb /data/export.rdb 2>&1)" || [[ ! -s "$data/export.rdb" ]]; then
        rm -f "$data/export.rdb"
        warn "Could not save data of tenant: $tenant"
        return 1
    fi
    chown --reference="$data" "$data/export.rdb"
    chmod 600 "$data/export.rdb"
    mv "$data/export.rdb" "$data/dump.rdb"
}

# Memory-only tenants must not reload an old snapshot at a later restart.
discard_snapshot() {
    local tenant="$1"
    
    if grep -q '^save ""' "${TENANTS_DIR}/${tenant}/redis.conf"; then
        rm -f "${TENANTS_DIR}/${tenant}/data/dump.rdb"
    fi
}

wait_healthy() {
    local tenant="$1"
    local max_wait="${2:-60}"
    local waited=0
    
    while [[ $waited -lt $max_wait ]]; do
        if grep -qx "healthy" <<< "$(docker inspect "redis-${tenant}" --format='{{.State.Health.Status}}' 2>/dev/null)"; then
            return 0
        fi
        sleep 1
        waited=$((waited + 1))
    done
    
    warn "Container did not become healthy within ${max_wait}s"
    return 1
}

start_container() {
    local tenant="$1"
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    local output
    
    cd "$tenant_dir"
    if ! output="$(docker-compose up -d --remove-orphans 2>&1)"; then
        echo "$output" >&2
        warn "Could not start containers of tenant: $tenant"
        return 1
    fi
    
    log "Waiting for container to be healthy..."
    wait_healthy "$tenant" || return 1
    success "Container is healthy"
}

stop_container() {
    local tenant="$1"
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    
    cd "$tenant_dir"
    docker-compose down
}

# Applies a changed docker-compose.yml or redis.conf to a running tenant. Call
# snapshot_tenant first, while the old password still works. Extra arguments go
# to docker-compose, for example "--no-deps redis". A snapshot stays in place if
# the container does not become healthy, so nothing is lost.
recreate_container() {
    local tenant="$1"
    shift
    
    if ! tenant_running "$tenant"; then
        log "Tenant is stopped, new settings apply at next start: $tenant"
        return 0
    fi
    
    cd "${TENANTS_DIR}/${tenant}"
    docker-compose up -d --force-recreate "$@" || return 1
    wait_healthy "$tenant" || return 1
    discard_snapshot "$tenant"
}

restart_container() {
    local tenant="$1"
    
    snapshot_tenant "$tenant" || return 1
    recreate_container "$tenant"
}

update_all_instances() {
    log "Starting rolling update of all Redis instances..."
    
    log "Pulling latest Redis image..."
    docker pull redis:7-alpine
    
    local updated=0
    local failed=0
    
    for tenant_dir in "${TENANTS_DIR}"/*; do
        [[ -d "$tenant_dir" ]] || continue
        local tenant=$(basename "$tenant_dir")
        tenant_running "$tenant" || continue
        
        log "Updating tenant: $tenant"
        if restart_container "$tenant"; then
            success "Updated: $tenant"
            updated=$((updated + 1))
        else
            warn "Failed to update: $tenant"
            failed=$((failed + 1))
        fi
        sleep 2
    done
    
    echo ""
    success "Update complete: $updated successful, $failed failed"
    [[ $failed -eq 0 ]]
}

get_container_stats() {
    local tenant="$1"
    
    if ! grep -q "^redis-${tenant}$" <<< "$(docker ps --format '{{.Names}}')"; then
        echo "STOPPED"
        return 1
    fi
    
    docker stats "redis-${tenant}" --no-stream --format "json"
}
