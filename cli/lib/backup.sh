#!/usr/bin/env bash
#
# CachePilot - Backup & Restore Library
#
# Manages automated and manual backups of tenant data with configurable
# retention, compression, and verification capabilities.
#
# Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
# Company: MSRV Digital
# Version: 2.1.2-Beta
# License: MIT
# Repository: https://github.com/MSRV-Digital/CachePilot
#
# Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
#

BACKUP_DIR="${BACKUPS_DIR:-/var/cachepilot/backups}"
BACKUP_RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-${CONFIG_BACKUP[retention_days]:-30}}"
# Every backup is kept this long. Older days keep only their newest backup.
BACKUP_KEEP_ALL_DAYS=7

backup_init() {
    BACKUP_DIR="${BACKUPS_DIR:-${BACKUP_DIR}}"
    mkdir -p "$BACKUP_DIR"
    chmod 750 "$BACKUP_DIR" 2>/dev/null || true
    log_debug "backup" "Backup system initialized" "" "{\"dir\":\"$BACKUP_DIR\",\"retention\":$BACKUP_RETENTION_DAYS}"
}

backup_create() {
    local tenant="$1"
    local backup_type="${2:-manual}"
    
    require_tenant "$tenant"
    
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    local timestamp=$(date +%Y%m%d_%H%M%S)
    local backup_file="$BACKUP_DIR/${tenant}_${timestamp}.tar.gz"
    
    log_info "backup" "Creating backup" "$tenant" "{\"type\":\"$backup_type\",\"file\":\"$backup_file\"}"
    
    rm -f "$BACKUP_DIR/${tenant}_"*.partial
    
    if ! export_tenant "$tenant"; then
        log_error "backup" "Could not save Redis data" "$tenant"
        return 1
    fi
    
    # Written under another name first, so a cut-off file never looks like a backup.
    # tar exits with 1 when a file changes while it reads, which only happens to
    # the RedisInsight database. Anything above 1 is a real failure.
    local tar_status=0
    (umask 077; tar -czf "$backup_file.partial" -C "$tenant_dir" . 2>/dev/null) || tar_status=$?
    discard_snapshot "$tenant"
    
    if [ "$tar_status" -le 1 ] && { [ "${CONFIG_BACKUP[verify_after_backup]:-true}" != "true" ] ||
            backup_verify "$backup_file.partial"; } && mv "$backup_file.partial" "$backup_file"; then
        local size=$(stat -c%s "$backup_file")
        log_info "backup" "Backup created successfully" "$tenant" "{\"file\":\"$backup_file\",\"size\":$size}"
        log_audit "${AUDIT_USER:-system}" "backup_created" "$tenant" "{\"file\":\"$backup_file\",\"type\":\"$backup_type\"}"
        
        echo "$timestamp" > "$tenant_dir/LAST_BACKUP"
        
        backup_cleanup "$tenant"
        return 0
    else
        log_error "backup" "Backup creation failed" "$tenant"
        rm -f "$backup_file.partial"
        return 1
    fi
}

# Accepts a file name from the backups folder, or a full path.
backup_path() {
    if [[ "$1" == /* ]]; then
        echo "$1"
    else
        echo "$BACKUP_DIR/$1"
    fi
}

# Replaces the tenant with a backup. The old folder and its data stay until the
# restored tenant is healthy, and come back if it does not start.
backup_restore() {
    local tenant="$1"
    local backup_file
    backup_file="$(backup_path "$2")"
    
    require_tenant "$tenant"
    
    if [ ! -f "$backup_file" ]; then
        log_error "backup" "Backup file not found" "$tenant" "{\"file\":\"$backup_file\"}"
        return 1
    fi
    
    local listing
    if ! listing="$(tar -tzf "$backup_file" 2>/dev/null)"; then
        log_error "backup" "Backup archive is damaged" "$tenant" "{\"file\":\"$backup_file\"}"
        return 1
    fi
    if grep -qE '^/|(^|/)\.\.(/|$)' <<< "$listing"; then
        log_error "backup" "Backup archive has unsafe paths" "$tenant" "{\"file\":\"$backup_file\"}"
        return 1
    fi
    
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    local work="$(dirname "$TENANTS_DIR")/.restore-${tenant}-$$"
    
    log_warn "backup" "Starting backup restore" "$tenant" "{\"file\":\"$backup_file\"}"
    
    mkdir -p "$work/new"
    if ! tar -xzf "$backup_file" -C "$work/new" 2>/dev/null || [ ! -f "$work/new/config.env" ]; then
        log_error "backup" "Backup could not be unpacked" "$tenant"
        rm -rf "$work"
        return 1
    fi
    if ! grep -qx "TENANT=${tenant}" "$work/new/config.env"; then
        log_error "backup" "Backup belongs to another tenant" "$tenant" "{\"file\":\"$backup_file\"}"
        rm -rf "$work"
        return 1
    fi
    
    if ! snapshot_tenant "$tenant" || ! stop_container "$tenant"; then
        log_error "backup" "Could not stop tenant for restore" "$tenant"
        rm -rf "$work"
        return 1
    fi
    
    cd "$work"
    mv "$tenant_dir" "$work/old"
    mv "$work/new" "$tenant_dir"
    write_tenant_compose "$tenant"
    
    if start_container "$tenant"; then
        discard_snapshot "$tenant"
        cd /
        rm -rf "$work"
        log_info "backup" "Backup restored successfully" "$tenant"
        log_audit "${AUDIT_USER:-system}" "backup_restored" "$tenant" "{\"file\":\"$backup_file\"}"
        return 0
    fi
    
    log_error "backup" "Restored tenant did not start, rolling back" "$tenant"
    (cd "$tenant_dir" && docker-compose down) >/dev/null 2>&1 || true
    cd "$work"
    mv "$tenant_dir" "$work/failed"
    mv "$work/old" "$tenant_dir"
    
    if start_container "$tenant"; then
        discard_snapshot "$tenant"
        cd /
        rm -rf "$work"
    else
        log_error "backup" "Rollback did not start, old data kept in place" "$tenant"
    fi
    return 1
}

backup_list() {
    local tenant="$1"
    local format="${2:-text}"
    
    if [ ! -d "$BACKUP_DIR" ]; then
        if [ "$format" = "json" ]; then
            echo '{"backups":[]}'
        fi
        return 0
    fi
    
    if [ "$format" = "json" ]; then
        echo -n '{"backups":['
        local first=true
        for backup in "$BACKUP_DIR/${tenant}_"*.tar.gz; do
            [ -f "$backup" ] || continue
            local filename=$(basename "$backup")
            local size=$(stat -c%s "$backup")
            local mtime=$(stat -c%Y "$backup")
            
            if [ "$first" = true ]; then
                first=false
            else
                echo -n ','
            fi
            echo -n "{\"file\":\"$filename\",\"size\":$size,\"timestamp\":$mtime}"
        done
        echo ']}'
    else
        ls -lh "$BACKUP_DIR/${tenant}_"*.tar.gz 2>/dev/null | awk '{print $9, $5, $6, $7, $8}'
    fi
}

backup_verify() {
    local backup_file
    backup_file="$(backup_path "$1")"
    
    if [ ! -f "$backup_file" ]; then
        log_error "backup" "Backup file not found for verification" "" "{\"file\":\"$backup_file\"}"
        return 1
    fi
    
    # grep must read to the end, or tar stops before it has checked the whole file
    if tar -tzf "$backup_file" 2>/dev/null | grep -x "./config.env" >/dev/null; then
        log_debug "backup" "Backup verification passed" "" "{\"file\":\"$backup_file\"}"
        return 0
    else
        log_error "backup" "Backup verification failed" "" "{\"file\":\"$backup_file\"}"
        return 1
    fi
}

backup_cleanup() {
    local tenant="$1"
    local oldest keep_all_from
    oldest=$(date -d "$BACKUP_RETENTION_DAYS days ago" +%Y%m%d)
    keep_all_from=$(date -d "$BACKUP_KEEP_ALL_DAYS days ago" +%Y%m%d)
    
    local backup day last_day=""
    while IFS= read -r backup; do
        [[ "$backup" =~ _([0-9]{8})_[0-9]{6}\.tar\.gz$ ]] || continue
        day="${BASH_REMATCH[1]}"
        
        if [[ "$day" < "$oldest" ]] || [[ "$day" < "$keep_all_from" && "$day" == "$last_day" ]]; then
            log_info "backup" "Removing old backup" "$tenant" "{\"file\":\"$(basename "$backup")\"}"
            rm -f "$backup"
        fi
        last_day="$day"
    done < <(printf '%s\n' "$BACKUP_DIR/${tenant}_"*.tar.gz | sort -r)
}

backup_schedule_enable() {
    local tenant="$1"
    local schedule="${2:-daily}"
    
    require_tenant "$tenant"
    log_info "backup" "Enabling backup schedule" "$tenant" "{\"schedule\":\"$schedule\"}"
    
    set_tenant_value "$tenant" BACKUP_ENABLED true
    set_tenant_value "$tenant" BACKUP_SCHEDULE "$schedule"
    
    log_audit "${AUDIT_USER:-system}" "backup_schedule_enabled" "$tenant" "{\"schedule\":\"$schedule\"}"
    return 0
}

backup_schedule_disable() {
    local tenant="$1"
    
    require_tenant "$tenant"
    log_info "backup" "Disabling backup schedule" "$tenant"
    
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    
    sed -i '/BACKUP_ENABLED=/d' "$tenant_dir/config.env"
    sed -i '/BACKUP_SCHEDULE=/d' "$tenant_dir/config.env"
    
    log_audit "${AUDIT_USER:-system}" "backup_schedule_disabled" "$tenant" "{}"
    return 0
}

backup_get_last() {
    local tenant="$1"
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    
    if [ -f "$tenant_dir/LAST_BACKUP" ]; then
        cat "$tenant_dir/LAST_BACKUP"
    else
        echo "never"
    fi
}

backup_auto_run() {
    log_info "backup" "Running automated backup for all tenants" ""
    
    local success=0
    local failed=0
    
    for tenant_dir in "${TENANTS_DIR}"/*; do
        [ -d "$tenant_dir" ] || continue
        local tenant=$(basename "$tenant_dir")
        
        if [ -f "$tenant_dir/config.env" ]; then
            load_tenant "$tenant"
            
            if [ "${BACKUP_ENABLED:-false}" = "true" ]; then
                # In a subshell, because error() exits
                if (backup_create "$tenant" "auto"); then
                    success=$((success + 1))
                    alert_resolve "$tenant" "Backup failed"
                else
                    failed=$((failed + 1))
                    alert_create "critical" "Backup failed" \
                        "The automatic backup of tenant ${tenant} failed" "$tenant" >/dev/null
                fi
            fi
        fi
    done
    
    log_info "backup" "Automated backup completed: $success successful, $failed failed"
    [ "$failed" -eq 0 ]
}

backup_status_overview() {
    local format="${1:-text}"
    
    if [ "$format" = "json" ]; then
        echo -n '{"tenants":['
        local first=true
        
        for tenant_dir in "${TENANTS_DIR}"/*; do
            [ -d "$tenant_dir" ] || continue
            local tenant=$(basename "$tenant_dir")
            
            local enabled="false"
            local schedule="-"
            local last_backup="never"
            
            if [ -f "$tenant_dir/config.env" ]; then
                load_tenant "$tenant"
                enabled="${BACKUP_ENABLED:-false}"
                schedule="${BACKUP_SCHEDULE:--}"
            fi
            
            last_backup=$(backup_get_last "$tenant")
            
            if [ "$first" = true ]; then
                first=false
            else
                echo -n ','
            fi
            
            echo -n "{\"tenant\":\"$tenant\",\"enabled\":$enabled,\"schedule\":\"$schedule\",\"last_backup\":\"$last_backup\"}"
        done
        
        echo ']}'
    else
        printf "%-20s %-12s %-10s %-20s\n" "TENANT" "ENABLED" "SCHEDULE" "LAST BACKUP"
        printf "%-20s %-12s %-10s %-20s\n" "──────────────────" "──────────" "────────" "──────────────────"
        
        for tenant_dir in "${TENANTS_DIR}"/*; do
            [ -d "$tenant_dir" ] || continue
            local tenant=$(basename "$tenant_dir")
            
            local enabled="No"
            local enabled_icon="✗"
            local schedule="-"
            local last_backup="never"
            
            if [ -f "$tenant_dir/config.env" ]; then
                load_tenant "$tenant"
                if [ "${BACKUP_ENABLED:-false}" = "true" ]; then
                    enabled="Yes"
                    enabled_icon="✓"
                fi
                schedule="${BACKUP_SCHEDULE:--}"
            fi
            
            last_backup=$(backup_get_last "$tenant")
            
            printf "%-20s %-12s %-10s %-20s\n" "$tenant" "$enabled_icon $enabled" "$schedule" "$last_backup"
        done
    fi
}

backup_enable_all() {
    log_info "backup" "Enabling backups for all tenants without backup"
    
    local enabled=0
    local skipped=0
    
    for tenant_dir in "${TENANTS_DIR}"/*; do
        [ -d "$tenant_dir" ] || continue
        local tenant=$(basename "$tenant_dir")
        
        if [ -f "$tenant_dir/config.env" ]; then
            load_tenant "$tenant"
            
            if [ "${BACKUP_ENABLED:-false}" != "true" ]; then
                if backup_schedule_enable "$tenant" "daily"; then
                    enabled=$((enabled + 1))
                fi
            else
                skipped=$((skipped + 1))
            fi
        fi
    done
    
    log_info "backup" "Bulk enable completed" "" "{\"enabled\":$enabled,\"skipped\":$skipped}"
    echo "Enabled backups for $enabled tenant(s), skipped $skipped already enabled"
}
