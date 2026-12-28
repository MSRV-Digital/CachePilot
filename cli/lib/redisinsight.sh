#!/usr/bin/env bash
#
# CachePilot - RedisInsight Management Library
#
# Manages RedisInsight web interface deployment with Nginx reverse proxy,
# HTTPS, and basic authentication for tenant access.
#
# Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
# Company: MSRV Digital
# Version: 2.1.2-Beta
# License: MIT
# Repository: https://github.com/MSRV-Digital/CachePilot
#
# Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
#

get_next_insight_port() {
    local start_port="${INSIGHT_PORT_START:-8300}"
    local end_port="${INSIGHT_PORT_END:-8599}"
    local used_ports=$(find "${TENANTS_DIR}" -name "config.env" -exec grep -h "^INSIGHT_PORT=" {} \; 2>/dev/null | cut -d= -f2 | sort -n)
    
    for port in $(seq $start_port $end_port); do
        if ! grep -q "^${port}$" <<< "$used_ports"; then
            echo "$port"
            return 0
        fi
    done
    
    error "No available RedisInsight ports in range ${start_port}-${end_port}"
}

# Removes the RedisInsight containers and settings of a tenant. Redis keeps running.
remove_insight() {
    local tenant="$1"
    
    docker rm -f "nginx-${tenant}" >/dev/null 2>&1 || true
    docker rm -f "redisinsight-${tenant}" >/dev/null 2>&1 || true
    sed -i '/^INSIGHT_\(PORT\|USER\|PASS\)=/d' "${TENANTS_DIR}/${tenant}/config.env"
    write_tenant_compose "$tenant"
}

# Without this, a failed enable would look enabled and could not be repeated.
rollback_failed_insight() {
    warn "RedisInsight did not start, removing it again: $INSIGHT_ROLLBACK_TENANT"
    remove_insight "$INSIGHT_ROLLBACK_TENANT"
    # The snapshot stays if Redis is not healthy, so nothing is lost
    ! wait_healthy "$INSIGHT_ROLLBACK_TENANT" 5 || discard_snapshot "$INSIGHT_ROLLBACK_TENANT"
}

enable_redisinsight() {
    local tenant="$1"
    require_tenant "$tenant"
    
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    load_tenant "$tenant"
    
    if [[ -n "${INSIGHT_PORT:-}" ]] && [[ "${INSIGHT_PORT:-0}" != "0" ]]; then
        warn "RedisInsight is already enabled for tenant: $tenant (Port: ${INSIGHT_PORT})"
        return 0
    fi
    
    local insight_port
    insight_port=$(get_next_insight_port)
    local insight_user="admin"
    local insight_pass=$(generate_password 16)
    
    log "Enabling RedisInsight for tenant: $tenant"
    log "  RedisInsight Port: ${insight_port}"
    log "  Public URL: https://${SERVER_URL}:${insight_port}"
    
    # Starting can recreate Redis, if an update has changed docker-compose.yml
    local was_running=false
    if tenant_running "$tenant"; then
        was_running=true
        export_tenant "$tenant" || error "Could not save data, nothing was changed: $tenant"
    fi
    
    INSIGHT_ROLLBACK_TENANT="$tenant"
    trap rollback_failed_insight EXIT
    
    set_tenant_value "$tenant" INSIGHT_PORT "$insight_port"
    set_tenant_value "$tenant" INSIGHT_USER "$insight_user"
    set_tenant_value "$tenant" INSIGHT_PASS "$insight_pass"
    
    mkdir -p "${tenant_dir}/redisinsight-data"
    chown -R 1000:1000 "${tenant_dir}/redisinsight-data"
    
    log "Generating HTTPS certificate..."
    generate_nginx_cert "$tenant"
    
    log "Creating authentication..."
    create_htpasswd "$tenant" "$insight_user" "$insight_pass"
    
    log "Creating nginx configuration..."
    create_nginx_config "$tenant" "$insight_port" "$insight_port"
    
    write_tenant_compose "$tenant"
    
    log "Starting containers..."
    cd "$tenant_dir"
    docker-compose up -d
    
    log "Waiting for containers to start..."
    sleep 5
    
    # Redis connection is automatically configured via environment variables
    # No manual database configuration needed
    log "RedisInsight will auto-configure Redis connection from environment variables"
    sleep 3
    
    wait_healthy "$tenant"
    [[ "$was_running" == false ]] || discard_snapshot "$tenant"
    
    if grep -q "^nginx-${tenant} Up" <<< "$(docker ps --format '{{.Names}} {{.Status}}')"; then
        trap - EXIT
        generate_handover "$tenant"
        success "RedisInsight enabled for tenant: $tenant"
        echo ""
        echo "Access RedisInsight:"
        echo "  Public URL: https://${SERVER_URL}:${insight_port}"
        echo "  Internal URL: https://${INTERNAL_IP}:${insight_port}"
        echo ""
        echo "Login Credentials:"
        echo "  Username: ${insight_user}"
        echo "  Password: ${insight_pass}"
        echo ""
        echo "Redis Connection Details (for RedisInsight):"
        echo "  Host: redis-${tenant}"
        echo "  Password: ${PASSWORD}"
        echo ""
        success "The Redis database connection is automatically configured in RedisInsight!"
        echo "Simply log in with the credentials above and start working immediately."
        echo ""
        warn "Note: The HTTPS certificate is self-signed. Accept the security warning in your browser."
        echo ""
    else
        error "Failed to start RedisInsight container"
    fi
}

disable_redisinsight() {
    local tenant="$1"
    require_tenant "$tenant"
    
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    load_tenant "$tenant"
    
    if [[ -z "${INSIGHT_PORT:-}" ]] || [[ "${INSIGHT_PORT:-0}" == "0" ]]; then
        warn "RedisInsight is not enabled for tenant: $tenant"
        return 0
    fi
    
    log "Disabling RedisInsight for tenant: $tenant"
    
    remove_insight "$tenant"
    generate_handover "$tenant"
    
    success "RedisInsight disabled for tenant: $tenant"
}

show_redisinsight_status() {
    local tenant="$1"
    require_tenant "$tenant"
    
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    load_tenant "$tenant"
    
    echo ""
    echo "RedisInsight Status for: $tenant"
    echo "=========================================="
    
    if [[ -z "${INSIGHT_PORT:-}" ]] || [[ "${INSIGHT_PORT:-0}" == "0" ]]; then
        echo -e "Status: ${RED}DISABLED${NC}"
        echo ""
        echo "To enable: cachepilot insight-enable $tenant"
        return 0
    fi
    
    if grep -q "^nginx-${tenant}$" <<< "$(docker ps --format '{{.Names}}')"; then
        echo -e "Status: ${GREEN}RUNNING${NC}"
        echo ""
        echo "Access URLs:"
        echo "  Public: https://${SERVER_URL}:${INSIGHT_PORT}"
        echo "  Internal: https://${INTERNAL_IP}:${INSIGHT_PORT}"
        echo ""
        echo "Login Credentials:"
        echo "  Username: ${INSIGHT_USER:-admin}"
        echo "  Password: ${INSIGHT_PASS:-<not set>}"
        echo ""
        echo "Redis Connection (for RedisInsight):"
        echo "  Host: redis-${tenant}"
        echo "  Password: ${PASSWORD}"
    else
        echo -e "Status: ${RED}STOPPED${NC}"
        echo "Port: ${INSIGHT_PORT}"
    fi
    
    echo ""
}
