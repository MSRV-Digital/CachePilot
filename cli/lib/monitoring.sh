#!/usr/bin/env bash
#
# CachePilot - Monitoring and Statistics Library
#
# Comprehensive monitoring with Redis INFO parsing, tenant status reporting,
# global statistics, metrics collection, and threshold checking.
#
# Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
# Company: MSRV Digital
# Version: 2.1.2-Beta
# License: MIT
# Repository: https://github.com/MSRV-Digital/CachePilot
#
# Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
#

METRICS_DIR="${LOGS_DIR:-/var/log/cachepilot}/metrics"

show_tenant_status() {
    local tenant="$1"
    local stats_mode="${2:-}"
    require_tenant "$tenant"
    
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    load_tenant "$tenant"
    
    local running_names
    running_names="$(docker ps --format '{{.Names}}')"
    
    echo ""
    echo "=========================================="
    echo "Tenant Status: $tenant"
    echo "=========================================="
    echo ""
    
    if ! grep -qx "redis-${tenant}" <<< "$running_names"; then
        echo -e "Status: ${RED}STOPPED${NC}"
        return 0
    fi
    
    echo -e "Status: ${GREEN}RUNNING${NC}"
    echo ""
    
    echo "Connection:"
    echo "  Host: ${INTERNAL_IP}"
    echo "  Port: $(tenant_port)"
    echo "  Created: $CREATED"
    echo ""
    
    # docker stats takes 2 seconds, --no-stats skips it.
    local stats=""
    if [[ "$stats_mode" != "--no-stats" ]]; then
        stats=$(get_container_stats "$tenant" 2>/dev/null) || stats=""
    fi
    if [[ -n "$stats" ]]; then
        local cpu=$(echo "$stats" | jq -r '.CPUPerc' 2>/dev/null | tr -d '%')
        local mem=$(echo "$stats" | jq -r '.MemUsage' 2>/dev/null | cut -d'/' -f1)
        local mem_limit=$(echo "$stats" | jq -r '.MemUsage' 2>/dev/null | cut -d'/' -f2)
        local mem_perc=$(echo "$stats" | jq -r '.MemPerc' 2>/dev/null | tr -d '%')
        
        # Only display if we got valid data
        if [[ -n "$cpu" ]] && [[ -n "$mem" ]]; then
            echo "Container Resources:"
            echo "  CPU: ${cpu}%"
            echo "  Memory: ${mem} / ${mem_limit} (${mem_perc}%)"
            echo ""
        fi
    fi
    
    if read_redis_info "$tenant"; then
        local hits="${INFO[keyspace_hits]}" misses="${INFO[keyspace_misses]}"
        
        echo "Redis Statistics:"
        echo "  Uptime: $(format_uptime "${INFO[uptime_in_seconds]}")"
        echo "  Connected Clients: ${INFO[connected_clients]}"
        echo "  Total Keys: ${INFO[keys]}"
        echo "  Memory Used: $(format_bytes "${INFO[used_memory]}")"
        echo "  Memory Peak: $(format_bytes "${INFO[used_memory_peak]}")"
        echo "  Memory Limit: ${MAXMEMORY}MB (Redis) / ${DOCKER_LIMIT}MB (Docker)"
        echo "  Total Commands: ${INFO[total_commands_processed]}"
        echo "  Keyspace Hits: $hits"
        echo "  Keyspace Misses: $misses"
        
        if [[ $((hits + misses)) -gt 0 ]]; then
            echo "  Hit Rate: $(awk "BEGIN {printf \"%.2f\", $hits / ($hits + $misses) * 100}")%"
        fi
        
        echo "  Evicted Keys: ${INFO[evicted_keys]}"
        echo ""
    fi
    
    local cert="${tenant_dir}/certs/redis.crt"
    if [[ -f "$cert" ]]; then
        local days_left expiry
        read -r days_left expiry <<< "$(cert_expiry "$cert")"
        
        echo "Certificate:"
        echo "  Expires: $expiry"
        echo "  Days Left: $days_left"
        
        if [[ $days_left -lt 30 ]]; then
            echo -e "  Status: ${RED}EXPIRING SOON${NC}"
        else
            echo -e "  Status: ${GREEN}OK${NC}"
        fi
        echo ""
    fi
    
    if [[ -n "${INSIGHT_PORT:-}" ]] && [[ "${INSIGHT_PORT:-0}" != "0" ]]; then
        echo "RedisInsight:"
        if grep -qx "nginx-${tenant}" <<< "$running_names"; then
            echo -e "  Status: ${GREEN}ENABLED${NC}"
            echo "  Public URL: https://${SERVER_URL}:${INSIGHT_PORT}"
            echo "  Internal URL: https://${INTERNAL_IP}:${INSIGHT_PORT}"
            echo "  Username: ${INSIGHT_USER:-admin}"
        else
            echo -e "  Status: ${RED}STOPPED${NC}"
            echo "  Port: ${INSIGHT_PORT}"
        fi
    else
        echo -e "RedisInsight: ${YELLOW}DISABLED${NC}"
    fi
    
    echo ""
}

list_all_tenants() {
    echo ""
    echo "Redis Tenants Overview"
    echo ""
    printf "%-20s %-8s %-8s %-15s %-15s %-12s %-10s %-10s %-10s\n" \
        "TENANT" "PORT" "STATUS" "MEMORY" "LIMIT" "CLIENTS" "KEYS" "UPTIME" "INSIGHT"
    printf "%-20s %-8s %-8s %-15s %-15s %-12s %-10s %-10s %-10s\n" \
        "--------------------" "--------" "--------" "---------------" "---------------" "------------" "----------" "----------" "----------"
    
    local running_names
    running_names="$(docker ps --format '{{.Names}}')"
    
    for tenant_dir in "${TENANTS_DIR}"/*; do
        if [[ -d "$tenant_dir" ]] && [[ -f "${tenant_dir}/config.env" ]]; then
            local tenant=$(basename "$tenant_dir")
            load_tenant "$tenant"
            
            local port="$(tenant_port)"
            local status="STOPPED"
            local memory="-"
            local limit="${MAXMEMORY:-256}/${DOCKER_LIMIT:-512}MB"
            local clients="-"
            local keys="-"
            local uptime="-"
            local insight="-"
            
            if grep -qx "redis-${tenant}" <<< "$running_names"; then
                status="${GREEN}RUNNING${NC}"
                
                if read_redis_info "$tenant"; then
                    clients="${INFO[connected_clients]}"
                    keys="${INFO[keys]}"
                    memory=$(format_bytes "${INFO[used_memory]}")
                    uptime=$(format_uptime "${INFO[uptime_in_seconds]}")
                fi
            else
                status="${RED}STOPPED${NC}"
            fi
            
            if [[ -n "${INSIGHT_PORT:-}" ]] && [[ "${INSIGHT_PORT:-0}" != "0" ]]; then
                if grep -qx "nginx-${tenant}" <<< "$running_names"; then
                    insight="${GREEN}ON${NC}"
                else
                    insight="${YELLOW}OFF${NC}"
                fi
            fi
            
            printf "%-20s %-8s %-8b %-15s %-15s %-12s %-10s %-10s %-8b\n" \
                "$tenant" "$port" "$status" "$memory" "$limit" "$clients" "$keys" "$uptime" "$insight"
        fi
    done
    
    echo ""
}

# Adds up all tenants into the array TOTAL and fills TENANT_ROWS with
# "name memory clients" for the running ones.
declare -A TOTAL=()
TENANT_ROWS=()
collect_global_stats() {
    TOTAL=([tenants]=0 [running]=0 [memory]=0 [clients]=0 [keys]=0 [commands]=0 [tls]=0 [plain]=0)
    TENANT_ROWS=()
    
    local running_names tenant_dir tenant
    running_names="$(docker ps --format '{{.Names}}')"
    
    for tenant_dir in "${TENANTS_DIR}"/*; do
        [[ -f "$tenant_dir/config.env" ]] || continue
        tenant=$(basename "$tenant_dir")
        TOTAL[tenants]=$((TOTAL[tenants] + 1))
        
        load_tenant "$tenant"
        [[ -z "${PORT_TLS:-${PORT:-}}" ]] || TOTAL[tls]=$((TOTAL[tls] + 1))
        [[ -z "${PORT_PLAIN:-}" ]] || TOTAL[plain]=$((TOTAL[plain] + 1))
        
        grep -qx "redis-${tenant}" <<< "$running_names" || continue
        TOTAL[running]=$((TOTAL[running] + 1))
        read_redis_info "$tenant" || continue
        
        TOTAL[memory]=$((TOTAL[memory] + INFO[used_memory]))
        TOTAL[clients]=$((TOTAL[clients] + INFO[connected_clients]))
        TOTAL[keys]=$((TOTAL[keys] + INFO[keys]))
        TOTAL[commands]=$((TOTAL[commands] + INFO[total_commands_processed]))
        TENANT_ROWS+=("$tenant ${INFO[used_memory]} ${INFO[connected_clients]}")
    done
    
    TOTAL[tls_ports]=$((${CONFIG_NETWORK[redis_tls_port_end]:-7599} - ${REDIS_PORT_START:-7300} + 1))
    TOTAL[plain_ports]=$((${CONFIG_NETWORK[redis_port_end]:-7899} - ${CONFIG_NETWORK[redis_plain_port_start]:-7600} + 1))
}

show_global_stats() {
    collect_global_stats
    
    echo ""
    echo "=========================================="
    echo "Global Redis Statistics"
    echo "=========================================="
    echo ""
    echo "Overview:"
    echo "  Total Tenants: ${TOTAL[tenants]}"
    echo "  Running: ${TOTAL[running]}"
    echo "  Stopped: $((TOTAL[tenants] - TOTAL[running]))"
    echo "  Total Memory Used: $(format_bytes "${TOTAL[memory]}")"
    echo "  Total Clients: ${TOTAL[clients]}"
    echo "  Total Keys: ${TOTAL[keys]}"
    echo ""
    
    local tenant mem clients
    if [[ ${#TENANT_ROWS[@]} -gt 0 ]]; then
        echo "Top 10 Tenants by Memory Usage:"
        echo ""
        printf "%-20s %-15s %-12s\n" "TENANT" "MEMORY" "CLIENTS"
        printf "%-20s %-15s %-12s\n" "--------------------" "---------------" "------------"
        while read -r tenant mem clients; do
            printf "%-20s %-15s %-12s\n" "$tenant" "$(format_bytes "$mem")" "$clients"
        done < <(printf '%s\n' "${TENANT_ROWS[@]}" | sort -k2,2rn | head -10)
        echo ""
        
        echo "Top 10 Tenants by Client Connections:"
        echo ""
        printf "%-20s %-12s %-15s\n" "TENANT" "CLIENTS" "MEMORY"
        printf "%-20s %-12s %-15s\n" "--------------------" "------------" "---------------"
        while read -r tenant mem clients; do
            printf "%-20s %-12s %-15s\n" "$tenant" "$clients" "$(format_bytes "$mem")"
        done < <(printf '%s\n' "${TENANT_ROWS[@]}" | sort -k3,3rn | head -10)
        echo ""
    fi
    
    echo "Capacity:"
    echo "  TLS Ports Used: ${TOTAL[tls]} / ${TOTAL[tls_ports]}"
    echo "  Plain-Text Ports Used: ${TOTAL[plain]} / ${TOTAL[plain_ports]}"
    echo ""
}

show_global_stats_json() {
    collect_global_stats
    
    cat <<EOF
{
  "timestamp": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")",
  "total_tenants": ${TOTAL[tenants]},
  "running_tenants": ${TOTAL[running]},
  "stopped_tenants": $((TOTAL[tenants] - TOTAL[running])),
  "total_memory_used": ${TOTAL[memory]},
  "total_clients": ${TOTAL[clients]},
  "total_keys": ${TOTAL[keys]},
  "total_commands": ${TOTAL[commands]},
  "available_ports": $((TOTAL[tls_ports] - TOTAL[tls]))
}
EOF
}

collect_tenant_metrics() {
    local tenant="$1"
    
    if [ -z "${tenant}" ]; then
        log_error "monitoring" "Tenant name required for metric collection"
        return 1
    fi
    
    if [ ! -d "${METRICS_DIR}" ]; then
        mkdir -p "${METRICS_DIR}"
    fi
    
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    if [ ! -d "${tenant_dir}" ]; then
        log_warn "monitoring" "Tenant not found for metric collection" "${tenant}"
        return 1
    fi
    
    if ! tenant_running "${tenant}"; then
        log_debug "monitoring" "Tenant not running, skipping metric collection" "${tenant}"
        return 0
    fi
    
    if ! read_redis_info "${tenant}"; then
        log_warn "monitoring" "Failed to get Redis info for metric collection" "${tenant}"
        return 1
    fi
    
    local timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    local metrics_file="${METRICS_DIR}/${tenant}_$(date +%Y-%m-%d).jsonl"
    
    cat <<EOF >> "${metrics_file}"
{"timestamp":"${timestamp}","epoch":$(date +%s),"tenant":"${tenant}","memory_used":${INFO[used_memory]},"memory_peak":${INFO[used_memory_peak]},"clients":${INFO[connected_clients]},"commands":${INFO[total_commands_processed]},"keyspace_hits":${INFO[keyspace_hits]},"keyspace_misses":${INFO[keyspace_misses]},"evicted_keys":${INFO[evicted_keys]},"expired_keys":${INFO[expired_keys]}}
EOF
    
    log_debug "monitoring" "Metrics collected successfully" "${tenant}"
    check_tenant_thresholds "${tenant}"
    
    return 0
}

collect_all_metrics() {
    log_info "monitoring" "Starting metric collection for all tenants"
    
    local collected=0
    local failed=0
    
    for tenant_dir in "${TENANTS_DIR}"/*; do
        if [ -d "${tenant_dir}" ]; then
            local tenant=$(basename "${tenant_dir}")
            
            if collect_tenant_metrics "${tenant}"; then
                collected=$((collected + 1))
            else
                failed=$((failed + 1))
            fi
        fi
    done
    
    log_info "monitoring" "Metric collection completed" "" "{\"collected\":${collected},\"failed\":${failed}}"
    [ "${failed}" -eq 0 ]
}

# Opens, updates or closes the alerts for one value of a tenant.
check_threshold() {
    local tenant="$1" title="$2" value="$3" warning="$4" critical="$5" message="$6"
    
    if [ "$value" -ge "$critical" ]; then
        alert_create "critical" "${title} critical" "$message" "$tenant" >/dev/null
        alert_resolve "$tenant" "${title} high"
    elif [ "$value" -ge "$warning" ]; then
        alert_create "warning" "${title} high" "$message" "$tenant" >/dev/null
        alert_resolve "$tenant" "${title} critical"
    else
        alert_resolve "$tenant" "${title} high"
        alert_resolve "$tenant" "${title} critical"
    fi
}

# Uses the INFO array that read_redis_info filled.
check_tenant_thresholds() {
    local tenant="$1"
    local maxmemory
    maxmemory="$(tenant_value "$tenant" MAXMEMORY)"
    load_monitoring_config
    
    local percent=$((INFO[used_memory] * 100 / (maxmemory * 1024 * 1024)))
    check_threshold "$tenant" "Memory usage" "$percent" \
        "${MEMORY_WARNING_PERCENT:-85}" "${MEMORY_CRITICAL_PERCENT:-95}" \
        "Tenant ${tenant} memory usage at ${percent}%"
    
    check_threshold "$tenant" "Client connections" "${INFO[connected_clients]}" \
        "${CLIENTS_WARNING:-900}" "${CLIENTS_CRITICAL:-950}" \
        "Tenant ${tenant} has ${INFO[connected_clients]} connected clients"
}

cleanup_old_metrics() {
    local days_to_keep="${1:-7}"
    
    if [ ! -d "${METRICS_DIR}" ]; then
        return 0
    fi
    
    log_info "monitoring" "Cleaning up metrics older than ${days_to_keep} days"
    
    local cutoff_date=$(date -d "${days_to_keep} days ago" +%Y-%m-%d 2>/dev/null || date -v-${days_to_keep}d +%Y-%m-%d 2>/dev/null)
    local deleted=0
    
    for metrics_file in "${METRICS_DIR}"/*.jsonl; do
        if [ -f "${metrics_file}" ]; then
            local filename=$(basename "${metrics_file}")
            local file_date=$(echo "${filename}" | grep -oP '\d{4}-\d{2}-\d{2}')
            
            if [ -n "${file_date}" ] && [ "${file_date}" \< "${cutoff_date}" ]; then
                rm -f "${metrics_file}"
                deleted=$((deleted + 1))
            fi
        fi
    done
    
    log_info "monitoring" "Metric cleanup completed" "" "{\"deleted\":${deleted}}"
    return 0
}

export -f show_tenant_status
export -f list_all_tenants
export -f show_global_stats
export -f show_global_stats_json
export -f collect_tenant_metrics
export -f collect_all_metrics
export -f check_tenant_thresholds
export -f cleanup_old_metrics
