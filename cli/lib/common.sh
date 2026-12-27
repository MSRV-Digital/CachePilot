#!/usr/bin/env bash
#
# CachePilot - Common Functions Library
#
# Core utility functions, configuration loading, validation helpers,
# and legacy function wrappers for backward compatibility.
#
# Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
# Company: MSRV Digital
# Version: 2.1.2-Beta
# License: MIT
# Repository: https://github.com/MSRV-Digital/CachePilot
#
# Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
#

declare -A CONFIG_PATHS
declare -A CONFIG_NETWORK
declare -A CONFIG_DEFAULTS
declare -A CONFIG_ORG
declare -A CONFIG_CERTS
declare -A CONFIG_MONITORING
declare -A CONFIG_BACKUP

parse_yaml() {
    local yaml_file="$1"
    local prefix="$2"
    local s='[[:space:]]*'
    local w='[a-zA-Z0-9_]*'
    local fs=$'\034'
    
    sed -ne "s|^\($s\):|\1|" \
         -e "s|^\($s\)\($w\)$s:${s}[\"']\(.*\)[\"']$s\$|\1$fs\2$fs\3|p" \
         -e "s|^\($s\)\($w\)$s:$s\(.*\)$s\$|\1$fs\2$fs\3|p" "$yaml_file" |
    awk -F$fs '{
        indent = length($1)/2;
        vname[indent] = $2;
        for (i in vname) {if (i > indent) {delete vname[i]}}
        if (length($3) > 0) {
            vn=""; for (i=0; i<indent; i++) {vn=(vn)(vname[i])("_")}
            value = $3;
            sub(/[[:space:]]*#.*$/, "", value);
            sub(/[[:space:]]+$/, "", value);
            printf("%s%s%s=\"%s\"\n", "'$prefix'",vn, $2, value);
        }
    }'
}

load_system_config() {
    local config_file="${CONFIG_FILE:-/etc/cachepilot/system.yaml}"
    
    if [[ ! -f "$config_file" ]]; then
        echo "ERROR: Configuration file not found: $config_file" >&2
        echo "Configuration files should be located in /etc/cachepilot/" >&2
        echo "Please run the installation or upgrade script to set up configuration." >&2
        return 1
    fi
    
    eval "$(parse_yaml "$config_file" "CONFIG_")"
    
    CONFIG_PATHS[base_dir]="${CONFIG_paths_base_dir}"
    CONFIG_PATHS[tenants_dir]="${CONFIG_paths_tenants_dir}"
    CONFIG_PATHS[ca_dir]="${CONFIG_paths_ca_dir}"
    CONFIG_PATHS[backups_dir]="${CONFIG_paths_backups_dir}"
    CONFIG_PATHS[logs_dir]="${CONFIG_paths_logs_dir}"
    CONFIG_PATHS[cli_dir]="${CONFIG_paths_cli_dir}"
    CONFIG_PATHS[api_dir]="${CONFIG_paths_api_dir}"
    CONFIG_PATHS[frontend_dir]="${CONFIG_paths_frontend_dir}"
    CONFIG_PATHS[config_dir]="${CONFIG_paths_config_dir}"
    CONFIG_PATHS[scripts_dir]="${CONFIG_paths_scripts_dir}"
    
    CONFIG_NETWORK[internal_ip]="${CONFIG_network_internal_ip}"
    CONFIG_NETWORK[public_ip]="${CONFIG_network_public_ip}"
    CONFIG_NETWORK[server_url]="${CONFIG_network_server_url:-}"
    CONFIG_NETWORK[redis_port_start]="${CONFIG_network_redis_port_start}"
    CONFIG_NETWORK[redis_port_end]="${CONFIG_network_redis_port_end}"
    CONFIG_NETWORK[redis_tls_port_end]="${CONFIG_network_redis_tls_port_end}"
    CONFIG_NETWORK[redis_plain_port_start]="${CONFIG_network_redis_plain_port_start}"
    CONFIG_NETWORK[insight_port_start]="${CONFIG_network_insight_port_start}"
    CONFIG_NETWORK[insight_port_end]="${CONFIG_network_insight_port_end}"
    
    CONFIG_DEFAULTS[redis_memory_mb]="${CONFIG_defaults_redis_memory_mb}"
    CONFIG_DEFAULTS[docker_memory_mb]="${CONFIG_defaults_docker_memory_mb}"
    
    CONFIG_ORG[name]="${CONFIG_organization_name}"
    CONFIG_ORG[contact_name]="${CONFIG_organization_contact_name}"
    CONFIG_ORG[contact_email]="${CONFIG_organization_contact_email}"
    CONFIG_ORG[contact_phone]="${CONFIG_organization_contact_phone}"
    CONFIG_ORG[contact_web]="${CONFIG_organization_contact_web}"
    
    CONFIG_CERTS[country]="${CONFIG_certificates_country}"
    CONFIG_CERTS[state]="${CONFIG_certificates_state}"
    CONFIG_CERTS[city]="${CONFIG_certificates_city}"
    CONFIG_CERTS[validity_days]="${CONFIG_certificates_validity_days}"
    
    CONFIG_MONITORING[health_check_interval]="${CONFIG_monitoring_health_check_interval}"
    CONFIG_MONITORING[alert_retention_days]="${CONFIG_monitoring_alert_retention_days}"
    CONFIG_MONITORING[metrics_retention_days]="${CONFIG_monitoring_metrics_retention_days}"
    
    CONFIG_BACKUP[retention_days]="${CONFIG_backup_retention_days}"
    CONFIG_BACKUP[compression]="${CONFIG_backup_compression}"
    CONFIG_BACKUP[verify_after_backup]="${CONFIG_backup_verify_after_backup}"
    
    BASE_DIR="${BASE_DIR:-${CONFIG_PATHS[base_dir]}}"
    TENANTS_DIR="${TENANTS_DIR:-${CONFIG_PATHS[tenants_dir]}}"
    CA_DIR="${CA_DIR:-${CONFIG_PATHS[ca_dir]}}"
    BACKUPS_DIR="${BACKUPS_DIR:-${CONFIG_PATHS[backups_dir]}}"
    LOGS_DIR="${LOGS_DIR:-${CONFIG_PATHS[logs_dir]}}"
    
    export BASE_DIR TENANTS_DIR CA_DIR BACKUPS_DIR LOGS_DIR
    
    INTERNAL_IP="${CONFIG_NETWORK[internal_ip]}"
    PUBLIC_IP="${CONFIG_NETWORK[public_ip]}"
    SERVER_URL="${CONFIG_NETWORK[server_url]:-${PUBLIC_IP}}"
    REDIS_PORT_START="${CONFIG_NETWORK[redis_port_start]}"
    REDIS_PORT_END="${CONFIG_NETWORK[redis_port_end]}"
    INSIGHT_PORT_START="${CONFIG_NETWORK[insight_port_start]}"
    INSIGHT_PORT_END="${CONFIG_NETWORK[insight_port_end]}"
    
    DEFAULT_REDIS_MEMORY="${CONFIG_DEFAULTS[redis_memory_mb]}"
    DEFAULT_DOCKER_MEMORY="${CONFIG_DEFAULTS[docker_memory_mb]}"
    
    ORGANIZATION="${CONFIG_ORG[name]}"
    CONTACT_NAME="${CONFIG_ORG[contact_name]}"
    CONTACT_EMAIL="${CONFIG_ORG[contact_email]}"
    CONTACT_PHONE="${CONFIG_ORG[contact_phone]}"
    CONTACT_WEB="${CONFIG_ORG[contact_web]}"
    
    CERT_COUNTRY="${CONFIG_CERTS[country]}"
    CERT_STATE="${CONFIG_CERTS[state]}"
    CERT_CITY="${CONFIG_CERTS[city]}"
    CERT_VALIDITY_DAYS="${CONFIG_CERTS[validity_days]}"
    
    # The shipped template has placeholders, which must not reach customers.
    if [[ -z "$ORGANIZATION" || "$ORGANIZATION" == "Your Organization" ]]; then
        ORGANIZATION="MSRV Digital"
        CONTACT_NAME="Patrick Schlesinger"
        CONTACT_EMAIL="cachepilot@msrv-digital.de"
        CONTACT_WEB="https://msrv-digital.de"
    fi
    
    return 0
}

# Reads thresholds and notification settings. Older docs named the notification
# keys email_enabled, email_to and so on, below "notifications:".
load_monitoring_config() {
    local config_file="${CONFIG_DIR:-/etc/cachepilot}/monitoring-config.yaml"
    [[ -z "${MONITORING_CONFIG_LOADED:-}" && -f "$config_file" ]] || return 0
    MONITORING_CONFIG_LOADED=true
    
    eval "$(parse_yaml "$config_file" "MON_")"
    
    DISK_SPACE_WARNING_PERCENT="${MON_disk_space_warning_percent:-80}"
    DISK_SPACE_CRITICAL_PERCENT="${MON_disk_space_critical_percent:-90}"
    CERT_EXPIRY_WARNING_DAYS="${MON_certificates_warning_days:-30}"
    CERT_EXPIRY_CRITICAL_DAYS="${MON_certificates_critical_days:-7}"
    MEMORY_WARNING_PERCENT="${MON_memory_warning_percent:-85}"
    MEMORY_CRITICAL_PERCENT="${MON_memory_critical_percent:-95}"
    CLIENTS_WARNING="${MON_redis_max_clients_warning:-900}"
    CLIENTS_CRITICAL="${MON_redis_max_clients_critical:-950}"
    
    EMAIL_ENABLED="${MON_notifications_email_enabled:-${MON_email_enabled:-false}}"
    EMAIL_FROM="${MON_notifications_email_from:-${MON_email_from:-cachepilot@localhost}}"
    EMAIL_TO="${MON_notifications_email_to:-${MON_email_to:-}}"
    WEBHOOK_ENABLED="${MON_notifications_webhook_enabled:-${MON_webhook_enabled:-false}}"
    WEBHOOK_URL="${MON_notifications_webhook_url:-${MON_webhook_url:-}}"
}

load_system_config

if [[ -f "${LIB_DIR}/logger.sh" ]]; then
    source "${LIB_DIR}/logger.sh"
    STRUCTURED_LOGGING=true
else
    STRUCTURED_LOGGING=false
fi

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log() {
    if [[ "$STRUCTURED_LOGGING" == "true" ]]; then
        log_info "common" "$*"
    else
        echo -e "${GREEN}[INFO]${NC} $*"
    fi
}

warn() {
    if [[ "$STRUCTURED_LOGGING" == "true" ]]; then
        log_warn "common" "$*"
    else
        echo -e "${YELLOW}[WARN]${NC} $*" >&2
    fi
}

error() {
    if [[ "$STRUCTURED_LOGGING" == "true" ]]; then
        log_error "common" "$*"
    else
        echo -e "${RED}[ERROR]${NC} $*" >&2
    fi
    exit 1
}

success() {
    if [[ "$STRUCTURED_LOGGING" == "true" ]]; then
        log_info "common" "✓ $*"
    else
        echo -e "${GREEN}[SUCCESS]${NC} $*"
    fi
}

# Rule for new tenants. Same rule as sanitize_tenant_name in the API.
validate_tenant_name() {
    local tenant="$1"
    if [[ ${#tenant} -lt 3 ]] || [[ ${#tenant} -gt 63 ]] ||
       [[ ! "$tenant" =~ ^[a-z][a-z0-9-]*[a-z0-9]$ ]] || [[ "$tenant" == *--* ]]; then
        error "Invalid tenant name. Use 3-63 lowercase letters, digits and single hyphens, starting with a letter."
    fi
    case "$tenant" in
        test|prod|dev|staging|localhost|redis|admin|root|system)
            error "Tenant name '$tenant' is reserved"
            ;;
    esac
}

# An empty name or one with a slash would point at other folders, which "rm" deletes.
tenant_exists() {
    local tenant="$1"
    [[ "$tenant" =~ ^[a-z0-9][a-z0-9-]{0,62}$ && -d "${TENANTS_DIR}/${tenant}" ]]
}

require_tenant() {
    local tenant="$1"
    if ! tenant_exists "$tenant"; then
        error "Tenant '$tenant' does not exist"
    fi
}

# Loads config.env into shell variables. Optional keys are cleared first, or a
# tenant without them would get the values of the tenant loaded before.
load_tenant() {
    unset SECURITY_MODE PERSISTENCE_MODE PORT PORT_TLS PORT_PLAIN \
        INSIGHT_PORT INSIGHT_USER INSIGHT_PASS BACKUP_ENABLED BACKUP_SCHEDULE
    source "${TENANTS_DIR}/$1/config.env"
}

# Port customers use. A plain-only tenant can keep a reserved TLS port.
tenant_port() {
    if [[ "${SECURITY_MODE:-tls-only}" == "plain-only" ]]; then
        echo "${PORT_PLAIN:-}"
    else
        echo "${PORT_TLS:-${PORT:-}}"
    fi
}

# Sets a key in config.env, also if older tenants lack it or have it twice.
set_tenant_value() {
    local file="${TENANTS_DIR}/$1/config.env"
    { grep -v "^$2=" "$file"; echo "$2=$3"; } > "$file.new"
    chmod --reference="$file" "$file.new"
    mv "$file.new" "$file"
}

# Get next available TLS port from the TLS range (7300-7599 by default)
# This is the primary port for TLS-encrypted connections
get_next_tls_port() {
    local start_port="${REDIS_PORT_START:-7300}"
    local end_port="${CONFIG_NETWORK[redis_tls_port_end]:-7599}"

    # Find all used TLS ports from existing tenants (using -exec to avoid subprocess blocking)
    local used_ports=$(find "${TENANTS_DIR}" -name "config.env" -exec grep -h "^PORT_TLS=" {} \; 2>/dev/null | cut -d= -f2
                       find "${TENANTS_DIR}" -name "config.env" -exec grep -h "^PORT=" {} \; 2>/dev/null | cut -d= -f2)
    used_ports=$(echo "$used_ports" | sort -n | uniq)

    # Find first available port in TLS range
    for port in $(seq $start_port $end_port); do
        if ! echo "$used_ports" | grep -q "^${port}$"; then
            echo "$port"
            return 0
        fi
    done

    error "No available TLS ports in range ${start_port}-${end_port}"
}

# Get next available Plain-Text port from the Plain-Text range (7600-7899 by default)
# This is used for plain-text connections when dual-mode or plain-only is enabled
get_next_plain_port() {
    local start_port="${CONFIG_NETWORK[redis_plain_port_start]:-7600}"
    local end_port="${CONFIG_NETWORK[redis_port_end]:-7899}"
    
    # Find all used Plain-Text ports from existing tenants (using -exec to avoid subprocess blocking)
    local used_ports=$(find "${TENANTS_DIR}" -name "config.env" -exec grep -h "^PORT_PLAIN=" {} \; 2>/dev/null | cut -d= -f2 | grep -v '^$' | sort -n | uniq)
    
    # Find first available port in Plain-Text range
    for port in $(seq $start_port $end_port); do
        if ! echo "$used_ports" | grep -q "^${port}$"; then
            echo "$port"
            return 0
        fi
    done
    
    error "No available Plain-Text ports in range ${start_port}-${end_port}"
}

# Calculate paired Plain-Text port for a given TLS port
# Uses +300 offset for predictable port pairing
# Example: TLS port 7300 -> Plain-Text port 7600
calculate_plain_port_from_tls() {
    local tls_port="$1"
    local offset=300
    echo $((tls_port + offset))
}

# Check if a port is already in use by any tenant
port_is_in_use() {
    local port="$1"
    # Find all used ports from existing tenants (using -exec to avoid subprocess blocking)
    local used_ports=$(find "${TENANTS_DIR}" -name "config.env" -exec grep -h "^PORT_TLS=" {} \; 2>/dev/null | cut -d= -f2
                       find "${TENANTS_DIR}" -name "config.env" -exec grep -h "^PORT_PLAIN=" {} \; 2>/dev/null | cut -d= -f2
                       find "${TENANTS_DIR}" -name "config.env" -exec grep -h "^PORT=" {} \; 2>/dev/null | cut -d= -f2)
    used_ports=$(echo "$used_ports" | grep -v '^$' | sort -n | uniq)
    
    echo "$used_ports" | grep -q "^${port}$"
}

generate_password() {
    openssl rand -base64 32 | tr -d "=+/" | cut -c1-32
}

format_bytes() {
    local bytes="${1:-0}"
    if [[ $bytes -ge 1073741824 ]]; then
        echo "$(awk "BEGIN {printf \"%.2f\", $bytes/1073741824}")GB"
    elif [[ $bytes -ge 1048576 ]]; then
        echo "$(awk "BEGIN {printf \"%.2f\", $bytes/1048576}")MB"
    elif [[ $bytes -ge 1024 ]]; then
        echo "$(awk "BEGIN {printf \"%.2f\", $bytes/1024}")KB"
    else
        echo "${bytes}B"
    fi
}

format_uptime() {
    local seconds="${1:-0}"
    local days=$((seconds / 86400))
    local hours=$(((seconds % 86400) / 3600))
    local minutes=$(((seconds % 3600) / 60))
    
    if [[ $days -gt 0 ]]; then
        echo "${days}d ${hours}h ${minutes}m"
    elif [[ $hours -gt 0 ]]; then
        echo "${hours}h ${minutes}m"
    else
        echo "${minutes}m"
    fi
}
