#!/usr/bin/env bash
#
# CachePilot - Tenant Management Library
#
# Manages tenant lifecycle including creation, removal, start/stop operations,
# configuration updates, and password rotation.
#
# Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
# Company: MSRV Digital
# Version: 2.1.2-Beta
# License: MIT
# Repository: https://github.com/MSRV-Digital/CachePilot
#
# Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
#

# Removes a half-created tenant, so a retry does not fail with "already exists".
rollback_failed_create() {
    local tenant="${CREATE_ROLLBACK_TENANT:-}"
    [[ -n "$tenant" ]] || return 0
    CREATE_ROLLBACK_TENANT=""
    
    warn "Tenant creation failed, removing: $tenant"
    (cd "${TENANTS_DIR}/${tenant}" && docker-compose down) >/dev/null 2>&1 || true
    rm -rf "${TENANTS_DIR:?}/${tenant}"
}

check_memory_limits() {
    if [[ ! "$1" =~ ^[1-9][0-9]{0,6}$ || ! "$2" =~ ^[1-9][0-9]{0,6}$ ]]; then
        error "Memory limits must be whole numbers in MB"
    fi
    if [[ $1 -ge $2 ]]; then
        error "maxmemory must be less than docker_limit"
    fi
}

create_tenant() {
    local tenant="$1"
    local maxmemory="${2:-${DEFAULT_REDIS_MEMORY:-256}}"
    local docker_limit="${3:-}"
    local security_mode="${4:-${CONFIG_defaults_security_mode:-tls-only}}"
    local persistence_mode="${5:-${CONFIG_defaults_persistence_mode:-memory-only}}"
    local user="${AUDIT_USER:-${USER:-system}}"
    
    if [[ -z "$docker_limit" && "$maxmemory" =~ ^[0-9]+$ ]]; then
        docker_limit=$((maxmemory * 2))
        log "Docker limit not specified, using default: ${docker_limit}MB"
    fi
    check_memory_limits "$maxmemory" "$docker_limit"
    
    # Validate persistence mode
    if [[ ! "$persistence_mode" =~ ^(memory-only|persistent)$ ]]; then
        error "Invalid persistence mode: $persistence_mode. Valid options: memory-only, persistent"
    fi
    
    validate_tenant_name "$tenant"
    
    if tenant_exists "$tenant"; then
        error "Tenant '$tenant' already exists"
    fi
    
    # Validate security mode
    if [[ ! "$security_mode" =~ ^(tls-only|dual-mode|plain-only)$ ]]; then
        error "Invalid security mode: $security_mode. Valid options: tls-only, dual-mode, plain-only"
    fi
    
    log_audit "$user" "tenant_create" "$tenant" "{\"status\":\"started\",\"security_mode\":\"$security_mode\"}"
    
    log "Creating new tenant: $tenant (mode: $security_mode)"
    
    # Allocate ports based on security mode
    local port_tls=""
    local port_plain=""
    
    case "$security_mode" in
        "tls-only")
            port_tls=$(get_next_tls_port)
            log "Allocated TLS port: $port_tls"
            ;;
        "dual-mode")
            port_tls=$(get_next_tls_port)
            # Try to use paired port (+300 offset), fallback to next available
            port_plain=$(calculate_plain_port_from_tls "$port_tls")
            if port_is_in_use "$port_plain"; then
                port_plain=$(get_next_plain_port)
                warn "Paired port not available, using: $port_plain"
            fi
            log "Allocated TLS port: $port_tls, Plain-Text port: $port_plain"
            ;;
        "plain-only")
            port_plain=$(get_next_plain_port)
            log "Allocated Plain-Text port: $port_plain"
            ;;
    esac
    
    local password=$(generate_password)
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    
    # From here on this run owns the folder: any failure removes it again.
    CREATE_ROLLBACK_TENANT="$tenant"
    trap rollback_failed_create EXIT
    
    mkdir -p "${tenant_dir}"/{data,certs,handover}
    
    # Create config.env with new format
    cat > "${tenant_dir}/config.env" << EOF
TENANT=${tenant}
SECURITY_MODE=${security_mode}
PERSISTENCE_MODE=${persistence_mode}
PORT_TLS=${port_tls}
PORT_PLAIN=${port_plain}
PASSWORD=${password}
MAXMEMORY=${maxmemory}
DOCKER_LIMIT=${docker_limit}
CREATED=$(date -Iseconds)
INSIGHT_PORT=0
BACKUP_ENABLED=true
BACKUP_SCHEDULE=daily
EOF
    
    # Generate TLS certificates (even for plain-only, in case mode is changed later)
    log "Generating TLS certificates..."
    generate_tenant_cert "$tenant"
    cp "${CA_DIR}/ca.crt" "${tenant_dir}/certs/"
    
    log "Creating Redis configuration (${persistence_mode})..."
    create_redis_config "$tenant" "$password" "$maxmemory" "$security_mode" "$persistence_mode"
    
    log "Creating Docker Compose configuration..."
    create_docker_compose "$tenant" "$port_tls" "$password" "$maxmemory" "$docker_limit" "$security_mode" "$port_plain"
    
    log "Starting container..."
    if start_container "$tenant"; then
        log "Generating handover package..."
        generate_handover "$tenant"
        
        CREATE_ROLLBACK_TENANT=""
        trap - EXIT
        
        log_audit "$user" "tenant_create" "$tenant" "{\"status\":\"success\",\"security_mode\":\"$security_mode\",\"port_tls\":\"$port_tls\",\"port_plain\":\"$port_plain\"}"
        
        echo ""
        success "Tenant created successfully: $tenant"
        echo ""
        echo "Security Mode: $security_mode"
        echo "Connection Details:"
        echo "  Host: ${INTERNAL_IP}"
        
        case "$security_mode" in
            "tls-only")
                echo "  TLS Port: $port_tls"
                echo "  Connection: rediss://:${password}@${INTERNAL_IP}:${port_tls}"
                ;;
            "dual-mode")
                echo "  TLS Port: $port_tls"
                echo "  Plain-Text Port: $port_plain"
                echo "  TLS Connection: rediss://:${password}@${INTERNAL_IP}:${port_tls}"
                echo "  Plain Connection: redis://:${password}@${INTERNAL_IP}:${port_plain}"
                ;;
            "plain-only")
                echo "  Plain-Text Port: $port_plain"
                echo "  Connection: redis://:${password}@${INTERNAL_IP}:${port_plain}"
                ;;
        esac
        
        echo "  Password: $password"
        echo ""
        echo "Handover package: ${tenant_dir}/handover/${tenant}-handover.zip"
    else
        log_audit "$user" "tenant_create" "$tenant" "{\"status\":\"failed\"}"
        error "Failed to start container for tenant: $tenant"
    fi
}

remove_tenant() {
    local tenant="$1"
    local force="${2:-}"
    local user="${AUDIT_USER:-${USER:-system}}"
    
    require_tenant "$tenant"
    
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    
    log_audit "$user" "tenant_delete" "$tenant" "{\"status\":\"requested\"}"
    
    if [[ "$force" != "--force" ]]; then
        warn "This will permanently delete tenant '$tenant' and all its data!"
        read -p "Type 'yes' to confirm: " confirm
        
        if [[ "$confirm" != "yes" ]]; then
            log_audit "$user" "tenant_delete" "$tenant" "{\"status\":\"cancelled\"}"
            error "Deletion cancelled"
        fi
        
        # Only now, so the open question did not block other commands
        lock_changes
        require_tenant "$tenant"
    else
        warn "Force deleting tenant '$tenant' and all its data!"
    fi
    
    log "Stopping containers..."
    docker rm -f "nginx-${tenant}" 2>/dev/null || true
    docker rm -f "redisinsight-${tenant}" 2>/dev/null || true
    docker rm -f "redis-${tenant}" 2>/dev/null || true
    
    log "Removing tenant directory..."
    rm -rf "$tenant_dir"
    alert_resolve "$tenant" || true
    
    log_audit "$user" "tenant_delete" "$tenant" "{\"status\":\"success\"}"
    
    success "Tenant removed: $tenant"
}

start_tenant() {
    local tenant="$1"
    local user="${AUDIT_USER:-${USER:-system}}"
    
    require_tenant "$tenant"
    
    log "Starting tenant: $tenant"
    
    # An update can have changed docker-compose.yml, and then this recreates Redis
    local was_running=false
    if tenant_running "$tenant"; then
        was_running=true
        export_tenant "$tenant" || error "Could not save data, nothing was changed: $tenant"
    fi
    
    if start_container "$tenant"; then
        [[ "$was_running" == false ]] || discard_snapshot "$tenant"
    else
        if tenant_running "$tenant"; then
            warn "Container started but health check timed out - may still be starting"
            log_audit "$user" "tenant_start" "$tenant" "{\"status\":\"success\",\"note\":\"health_check_timeout\"}"
            success "Tenant started: $tenant (health check pending)"
            return 0
        else
            log_audit "$user" "tenant_start" "$tenant" "{\"status\":\"failed\"}"
            error "Failed to start tenant: $tenant"
        fi
    fi
    
    log_audit "$user" "tenant_start" "$tenant" "{\"status\":\"success\"}"
    
    success "Tenant started: $tenant"
}

stop_tenant() {
    local tenant="$1"
    local user="${AUDIT_USER:-${USER:-system}}"
    
    require_tenant "$tenant"
    
    log "Stopping tenant: $tenant"
    stop_container "$tenant"
    
    log_audit "$user" "tenant_stop" "$tenant" "{\"status\":\"success\"}"
    
    success "Tenant stopped: $tenant"
}

restart_tenant() {
    local tenant="$1"
    local user="${AUDIT_USER:-${USER:-system}}"
    
    require_tenant "$tenant"
    
    log "Restarting tenant: $tenant"
    if tenant_running "$tenant"; then
        restart_container "$tenant" || error "Failed to restart tenant: $tenant"
    else
        start_container "$tenant" || error "Failed to start tenant: $tenant"
    fi
    
    log_audit "$user" "tenant_restart" "$tenant" "{\"status\":\"success\"}"
    
    success "Tenant restarted: $tenant"
}

set_memory_limits() {
    local tenant="$1"
    local maxmemory="$2"
    local docker_limit="$3"
    local user="${AUDIT_USER:-${USER:-system}}"
    
    require_tenant "$tenant"
    check_memory_limits "$maxmemory" "$docker_limit"
    
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    
    log "Updating memory limits for tenant: $tenant"
    log "  Redis maxmemory: ${maxmemory}MB"
    log "  Docker limit: ${docker_limit}MB"
    
    snapshot_tenant "$tenant" || error "Could not save data, nothing was changed: $tenant"
    
    set_tenant_value "$tenant" MAXMEMORY "$maxmemory"
    set_tenant_value "$tenant" DOCKER_LIMIT "$docker_limit"
    
    sed -i "s/^maxmemory .*/maxmemory ${maxmemory}mb/" "${tenant_dir}/redis.conf"
    
    write_tenant_compose "$tenant"
    
    log "Recreating container..."
    recreate_container "$tenant" || error "Failed to apply memory limits: $tenant"
    
    log_audit "$user" "tenant_modify" "$tenant" "{\"action\":\"set_memory_limits\",\"maxmemory\":$maxmemory,\"docker_limit\":$docker_limit}"
    
    success "Memory limits updated for tenant: $tenant"
}

rotate_password() {
    local tenant="$1"
    local user="${AUDIT_USER:-${USER:-system}}"
    
    require_tenant "$tenant"
    
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    load_tenant "$tenant"
    
    local new_password=$(generate_password)
    
    log "Rotating password for tenant: $tenant"
    
    snapshot_tenant "$tenant" || error "Could not save data, nothing was changed: $tenant"
    
    set_tenant_value "$tenant" PASSWORD "$new_password"
    sed -i "s/^requirepass .*/requirepass ${new_password}/" "${tenant_dir}/redis.conf"
    
    write_tenant_compose "$tenant"
    
    log "Recreating container..."
    recreate_container "$tenant" || error "Failed to apply new password: $tenant"
    
    log "Regenerating handover package..."
    generate_handover "$tenant"
    
    log_audit "$user" "password_rotate" "$tenant" "{\"status\":\"success\"}"
    
    success "Password rotated for tenant: $tenant"
    echo "New password: $new_password"
    echo "New handover package: ${tenant_dir}/handover/${tenant}-handover.zip"
}

set_access_mode() {
    local tenant="$1"
    local new_mode="$2"
    local user="${AUDIT_USER:-${USER:-system}}"
    
    require_tenant "$tenant"
    
    # Validate security mode
    if [[ ! "$new_mode" =~ ^(tls-only|dual-mode|plain-only)$ ]]; then
        error "Invalid security mode: $new_mode. Valid options: tls-only, dual-mode, plain-only"
    fi
    
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    load_tenant "$tenant"
    
    local current_mode="${SECURITY_MODE:-tls-only}"
    
    if [[ "$current_mode" == "$new_mode" ]]; then
        warn "Tenant is already in $new_mode mode"
        return 0
    fi
    
    log "Changing security mode for tenant: $tenant"
    log "  Current mode: $current_mode"
    log "  New mode: $new_mode"
    
    # Handle port allocation based on mode change
    local port_tls="${PORT_TLS:-${PORT:-}}"
    local port_plain="${PORT_PLAIN:-}"
    
    case "$new_mode" in
        "tls-only")
            # Switching to TLS only - ensure we have TLS port
            if [[ -z "$port_tls" ]]; then
                port_tls=$(get_next_tls_port)
                log "Allocated new TLS port: $port_tls"
            fi
            port_plain=""  # Clear plain port
            ;;
        "dual-mode")
            # Switching to dual mode - ensure we have both ports
            if [[ -z "$port_tls" ]]; then
                port_tls=$(get_next_tls_port)
                log "Allocated new TLS port: $port_tls"
            fi
            if [[ -z "$port_plain" ]]; then
                port_plain=$(calculate_plain_port_from_tls "$port_tls")
                if port_is_in_use "$port_plain"; then
                    port_plain=$(get_next_plain_port)
                fi
                log "Allocated new Plain-Text port: $port_plain"
            fi
            ;;
        "plain-only")
            # Switching to plain only - ensure we have plain port
            if [[ -z "$port_plain" ]]; then
                port_plain=$(get_next_plain_port)
                log "Allocated new Plain-Text port: $port_plain"
            fi
            # Keep TLS port in config but don't use it
            ;;
    esac
    
    snapshot_tenant "$tenant" || error "Could not save data, nothing was changed: $tenant"
    
    # Update config.env
    set_tenant_value "$tenant" SECURITY_MODE "$new_mode"
    set_tenant_value "$tenant" PORT_TLS "$port_tls"
    set_tenant_value "$tenant" PORT_PLAIN "$port_plain"
    
    # Regenerate Redis configuration
    log "Updating Redis configuration..."
    create_redis_config "$tenant" "$PASSWORD" "$MAXMEMORY" "$new_mode" "${PERSISTENCE_MODE:-persistent}"
    
    # Regenerate Docker Compose configuration
    log "Updating Docker Compose configuration..."
    write_tenant_compose "$tenant"
    
    # RedisInsight keeps connection details in its database: rebuild it for the new mode
    rm -f "${tenant_dir}/redisinsight-data/redisinsight.db"
    
    log "Recreating container..."
    recreate_container "$tenant" || error "Failed to apply new security mode: $tenant"
    
    # Regenerate handover package
    log "Regenerating handover package..."
    generate_handover "$tenant"
    
    log_audit "$user" "tenant_modify" "$tenant" "{\"action\":\"set_access_mode\",\"old_mode\":\"$current_mode\",\"new_mode\":\"$new_mode\"}"
    
    echo ""
    success "Security mode updated for tenant: $tenant"
    echo ""
    echo "New Security Mode: $new_mode"
    echo "Connection Details:"
    echo "  Host: ${INTERNAL_IP}"
    
    case "$new_mode" in
        "tls-only")
            echo "  TLS Port: $port_tls"
            echo "  Connection: rediss://:${PASSWORD}@${INTERNAL_IP}:${port_tls}"
            ;;
        "dual-mode")
            echo "  TLS Port: $port_tls"
            echo "  Plain-Text Port: $port_plain"
            echo "  TLS Connection: rediss://:${PASSWORD}@${INTERNAL_IP}:${port_tls}"
            echo "  Plain Connection: redis://:${PASSWORD}@${INTERNAL_IP}:${port_plain}"
            ;;
        "plain-only")
            echo "  Plain-Text Port: $port_plain"
            echo "  Connection: redis://:${PASSWORD}@${INTERNAL_IP}:${port_plain}"
            ;;
    esac
    echo ""
    echo "New handover package: ${tenant_dir}/handover/${tenant}-handover.zip"
}

show_logs() {
    local tenant="$1"
    local lines="${2:-50}"
    local follow="${3:-}"
    
    require_tenant "$tenant"
    [[ "$lines" =~ ^[0-9]+$ ]] || error "The number of lines must be a whole number"
    [[ -z "$follow" || "$follow" == "-f" ]] || error "Unknown option: $follow"
    
    docker logs ${follow:+--follow} --tail "$lines" "redis-${tenant}"
}
