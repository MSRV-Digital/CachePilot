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
    local start_port=8300
    local end_port=8399
    local used_ports=$(find "${TENANTS_DIR}" -name "config.env" -exec grep -h "^INSIGHT_PORT=" {} \; 2>/dev/null | cut -d= -f2 | sort -n)
    
    for port in $(seq $start_port $end_port); do
        if ! echo "$used_ports" | grep -q "^${port}$"; then
            echo "$port"
            return 0
        fi
    done
    
    error "No available RedisInsight ports in range ${start_port}-${end_port}"
}

enable_redisinsight() {
    local tenant="$1"
    require_tenant "$tenant"
    
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    source "${tenant_dir}/config.env"
    
    if [[ -n "${INSIGHT_PORT:-}" ]] && [[ "${INSIGHT_PORT:-0}" != "0" ]]; then
        warn "RedisInsight is already enabled for tenant: $tenant (Port: ${INSIGHT_PORT})"
        return 0
    fi
    
    local insight_port=$(get_next_insight_port)
    local insight_user="admin"
    local insight_pass=$(generate_password 16)
    
    log "Enabling RedisInsight for tenant: $tenant"
    log "  RedisInsight Port: ${insight_port}"
    log "  Public URL: https://${SERVER_URL}:${insight_port}"
    
    {
        echo "INSIGHT_PORT=${insight_port}"
        echo "INSIGHT_USER=${insight_user}"
        echo "INSIGHT_PASS=${insight_pass}"
    } >> "${tenant_dir}/config.env"
    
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
    
    if docker ps --format '{{.Names}}' | grep -q "^nginx-${tenant}$"; then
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
    source "${tenant_dir}/config.env"
    
    if [[ -z "${INSIGHT_PORT:-}" ]] || [[ "${INSIGHT_PORT:-0}" == "0" ]]; then
        warn "RedisInsight is not enabled for tenant: $tenant"
        return 0
    fi
    
    log "Disabling RedisInsight for tenant: $tenant"
    
    docker rm -f "nginx-${tenant}" 2>/dev/null || true
    docker rm -f "redisinsight-${tenant}" 2>/dev/null || true
    
    sed -i '/^INSIGHT_PORT=/d' "${tenant_dir}/config.env"
    sed -i '/^INSIGHT_USER=/d' "${tenant_dir}/config.env"
    sed -i '/^INSIGHT_PASS=/d' "${tenant_dir}/config.env"
    
    write_tenant_compose "$tenant"
    
    success "RedisInsight disabled for tenant: $tenant"
}

show_redisinsight_status() {
    local tenant="$1"
    require_tenant "$tenant"
    
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    source "${tenant_dir}/config.env"
    
    echo ""
    echo "RedisInsight Status for: $tenant"
    echo "=========================================="
    
    if [[ -z "${INSIGHT_PORT:-}" ]] || [[ "${INSIGHT_PORT:-0}" == "0" ]]; then
        echo -e "Status: ${RED}DISABLED${NC}"
        echo ""
        echo "To enable: cachepilot insight-enable $tenant"
        return 0
    fi
    
    if docker ps --format '{{.Names}}' | grep -q "^nginx-${tenant}$"; then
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
