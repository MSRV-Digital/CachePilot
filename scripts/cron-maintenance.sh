#!/usr/bin/env bash
#
# CachePilot - Automated Maintenance Script
#
# Performs automated maintenance tasks including certificate renewal,
# health checks, metric collection, and alert management.
# Designed to run via cron.
#
# Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
# Version: 2.1.2-Beta
# License: MIT
#

set -euo pipefail

# Paths
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(dirname "$SCRIPT_DIR")"
REDIS_MGR="/usr/local/bin/cachepilot"
LIB_DIR="${BASE_DIR}/cli/lib"

# Export LIB_DIR for common.sh
export LIB_DIR

# Source required libraries (these will load paths from config)
source "${BASE_DIR}/cli/lib/common.sh"
source "${BASE_DIR}/cli/lib/docker.sh"
source "${BASE_DIR}/cli/lib/health.sh"
source "${BASE_DIR}/cli/lib/alerts.sh"
source "${BASE_DIR}/cli/lib/monitoring.sh"
source "${BASE_DIR}/cli/lib/backup.sh"

# Use configured log directory (loaded from common.sh)
LOG_FILE="${LOGS_DIR}/maintenance-$(date +%Y%m%d).log"

# Initialize directories
mkdir -p "$LOGS_DIR"

# Initialize logging
log_init

#######################################
# Log message to maintenance log file
# Arguments:
#   $* - Message to log
#######################################
log_message() {
    echo "[$(date -Iseconds)] $*" | tee -a "$LOG_FILE"
}

#######################################
# Main maintenance routine
#######################################
main() {
    log_message "=== Starting Redis Maintenance ==="
    log_info "maintenance" "Starting automated maintenance tasks"
    
    # 1. System Health Check
    log_message "Running system health check..."
    local health_status
    local health_code=0
    health_status=$(health_check_system 2>&1) || health_code=$?
    
    if [ $health_code -eq 0 ]; then
        log_message "✓ System health: HEALTHY"
        log_info "maintenance" "System health check passed"
    elif [ $health_code -eq 1 ]; then
        log_message "⚠ System health: DEGRADED"
        log_warn "maintenance" "System health check shows degraded status"
        echo "$health_status" >> "$LOG_FILE"
    else
        log_message "✗ System health: UNHEALTHY"
        log_error "maintenance" "System health check failed"
        echo "$health_status" >> "$LOG_FILE"
        
        # Create critical alert for unhealthy system
        alert_create "critical" "System health check failed" \
            "Automated maintenance detected unhealthy system status" "" >/dev/null || true
    fi
    [ $health_code -ge 2 ] || alert_resolve "" "System health check failed" || true
    
    # 2. Certificate Management
    log_message "Checking certificates..."
    local cert_status
    local cert_code=0
    cert_status=$(health_check_certificates 2>&1) || cert_code=$?
    
    if [ $cert_code -eq 0 ]; then
        log_message "✓ All certificates valid"
    elif [ $cert_code -eq 1 ]; then
        log_message "⚠ Certificate warnings detected"
        echo "$cert_status" >> "$LOG_FILE"
    else
        log_message "✗ Certificate issues detected"
        echo "$cert_status" >> "$LOG_FILE"
    fi
    
    log_message "Checking for expiring certificates..."
    "$REDIS_MGR" check-certs >> "$LOG_FILE" 2>&1 || true
    
    log_message "Renewing expiring certificates..."
    "$REDIS_MGR" renew-certs all >> "$LOG_FILE" 2>&1 ||
        log_message "✗ Some certificates could not be renewed, see above"
    
    # 3. Metric Collection
    log_message "Collecting metrics for all tenants..."
    if collect_all_metrics >> "$LOG_FILE" 2>&1; then
        log_message "✓ Metric collection completed"
    else
        log_message "⚠ Metric collection had errors"
        log_warn "maintenance" "Metric collection encountered errors"
    fi
    
    # 4. Alert Management
    log_message "Checking active alerts..."
    local unresolved_alerts
    unresolved_alerts=$(alert_list "" "" "false" | jq length) || unresolved_alerts=0
    log_message "  Active alerts: ${unresolved_alerts}"
    
    if [[ "$unresolved_alerts" -gt 0 ]]; then
        log_warn "maintenance" "There are ${unresolved_alerts} unresolved alerts"
    fi
    
    # 5. Automated Backups
    log_message "Running automated backups..."
    backup_init
    if (
        flock -w 600 9 || { echo "Another CachePilot command is still running"; exit 1; }
        backup_auto_run
    ) 9>/run/lock/cachepilot.lock >> "$LOG_FILE" 2>&1; then
        log_message "✓ Automated backups completed"
    else
        log_message "✗ Automated backups had errors, see above"
        log_error "maintenance" "Automated backups had errors"
    fi
    
    # 6. Cleanup Tasks
    log_message "Running cleanup tasks..."
    
    # Clean up old maintenance logs
    log_message "  Cleaning up old maintenance logs (>30 days)..."
    local deleted_logs=$(find "$LOGS_DIR" -name "maintenance-*.log" -mtime +30 -delete -print | wc -l)
    log_message "  Deleted ${deleted_logs} old maintenance log(s)"
    
    # Clean up old metrics (using configured retention)
    local metrics_retention="${CONFIG_MONITORING[metrics_retention_days]:-7}"
    log_message "  Cleaning up old metrics (>${metrics_retention} days)..."
    cleanup_old_metrics "$metrics_retention" >> "$LOG_FILE" 2>&1
    
    # Clean up old resolved alerts (using configured retention)
    local alert_retention="${CONFIG_MONITORING[alert_retention_days]:-30}"
    log_message "  Cleaning up old resolved alerts (>${alert_retention} days)..."
    alert_cleanup "$alert_retention" >> "$LOG_FILE" 2>&1 || true
    
    # 7. Generate Statistics Report
    log_message "Generating statistics report..."
    "$REDIS_MGR" stats >> "$LOG_FILE" 2>&1 || true
    
    # 8. Disk Space Check
    log_message "Checking disk space..."
    local disk_status
    local disk_code=0
    disk_status=$(health_check_disk_space 2>&1) || disk_code=$?
    
    if [ $disk_code -eq 0 ]; then
        log_message "✓ Disk space: OK"
        echo "  ${disk_status}" >> "$LOG_FILE"
    elif [ $disk_code -eq 1 ]; then
        log_message "⚠ Disk space: WARNING"
        echo "  ${disk_status}" >> "$LOG_FILE"
    else
        log_message "✗ Disk space: CRITICAL"
        echo "  ${disk_status}" >> "$LOG_FILE"
    fi
    
    # 9. Docker Status Check
    log_message "Checking Docker daemon..."
    if health_check_docker >> "$LOG_FILE" 2>&1; then
        log_message "✓ Docker daemon: HEALTHY"
    else
        log_message "✗ Docker daemon: UNHEALTHY"
        log_error "maintenance" "Docker daemon health check failed"
    fi
    
    # 10. RedisInsight Health Check
    log_message "Checking RedisInsight instances..."
    local insight_running
    insight_running=$(docker ps --format '{{.Names}}' | grep -c '^nginx-') || true
    log_message "  RedisInsight instances: ${insight_running} running"
    
    # 11. API Service Status Check
    log_message "Checking API service..."
    if systemctl is-active --quiet cachepilot-api 2>/dev/null; then
        log_message "✓ API service: RUNNING"
    else
        log_message "⚠ API service: STOPPED or NOT INSTALLED"
        log_warn "maintenance" "API service is not running"
    fi
    
    # 12. Security Mode Validation
    log_message "Validating tenant security modes..."
    # grep -c prints 0 and fails when nothing matches
    local configs
    configs=$(cat "${TENANTS_DIR}"/*/config.env 2>/dev/null) || configs=""
    local tls_only dual_mode plain_only memory_only_count persistent_count
    tls_only=$(grep -c "^SECURITY_MODE=tls-only" <<< "$configs") || true
    dual_mode=$(grep -c "^SECURITY_MODE=dual-mode" <<< "$configs") || true
    plain_only=$(grep -c "^SECURITY_MODE=plain-only" <<< "$configs") || true
    log_message "  Security modes: TLS-only=${tls_only}, Dual=${dual_mode}, Plain=${plain_only}"
    
    # 13. Persistence Mode Check
    log_message "Checking persistence modes..."
    memory_only_count=$(grep -c "^PERSISTENCE_MODE=memory-only" <<< "$configs") || true
    persistent_count=$(grep -c "^PERSISTENCE_MODE=persistent" <<< "$configs") || true
    log_message "  Persistence: Memory-only=${memory_only_count}, Persistent=${persistent_count}"
    
    # 14. Error Pattern Analysis
    log_message "Analyzing error patterns..."
    local error_count
    error_count=$(log_query main "" 100 | grep -c '"level":"ERROR"') || true
    log_message "  Recent errors (last 100 entries): ${error_count}"
    if [[ "$error_count" -gt 10 ]]; then
        log_warn "maintenance" "High error count detected: ${error_count} errors in last 100 log entries"
    fi
    
    # Final Summary
    log_message "=== Maintenance Complete ==="
    log_info "maintenance" "Automated maintenance tasks completed"
    
    # Log comprehensive summary to structured log
    log_info "maintenance" "Maintenance summary" "" "{\"health_code\":${health_code},\"cert_code\":${cert_code},\"disk_code\":${disk_code},\"unresolved_alerts\":${unresolved_alerts},\"insight_running\":${insight_running},\"memory_only\":${memory_only_count},\"persistent\":${persistent_count},\"recent_errors\":${error_count}}"
}

# Run main maintenance routine
main

exit 0
