#!/usr/bin/env bash
#
# CachePilot - Alert and Notification Library
#
# Alert generation, storage, notification (email/webhook), and alert lifecycle
# management with history tracking.
#
# Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
# Company: MSRV Digital
# Version: 2.1.2-Beta
# License: MIT
# Repository: https://github.com/MSRV-Digital/CachePilot
#
# Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
#

ALERTS_DIR="${LOGS_DIR:-/var/log/cachepilot}/alerts"
ALERTS_HISTORY="${ALERTS_DIR}/history.json"

ALERT_SEVERITY_INFO="info"
ALERT_SEVERITY_WARNING="warning"
ALERT_SEVERITY_CRITICAL="critical"

alert_init() {
    load_monitoring_config
    
    mkdir -p "${ALERTS_DIR}"
    [ -s "${ALERTS_HISTORY}" ] || echo "[]" > "${ALERTS_HISTORY}"
}

# Rewrites the history with a jq program. Uses the same lock as resolve_alert in
# the API. A failing jq leaves the history as it is.
_alert_update() {
    (
        flock 8
        if ! jq "$@" "${ALERTS_HISTORY}" > "${ALERTS_HISTORY}.tmp"; then
            log_error "alerts" "Could not update the alert history" >&2
            exit 1
        fi
        mv "${ALERTS_HISTORY}.tmp" "${ALERTS_HISTORY}"
    ) 8>"${ALERTS_HISTORY}.lock"
}

# Creates an alert. If the same problem is still open, only its message changes and
# nobody is notified again.
alert_create() {
    local severity="$1"
    local title="$2"
    local message="$3"
    local tenant="${4:-}"
    
    if [[ ! "${severity}" =~ ^(info|warning|critical)$ ]]; then
        log_error "alerts" "Invalid alert severity: ${severity}"
        return 1
    fi
    
    if [ -z "${title}" ] || [ -z "${message}" ]; then
        log_error "alerts" "Alert title and message are required"
        return 1
    fi
    
    alert_init
    
    local alert_id="alert_$(date +%s)_$$_${RANDOM}"
    
    _alert_update --arg id "${alert_id}" --arg severity "${severity}" --arg title "${title}" \
        --arg message "${message}" --arg tenant "${tenant}" '
        ($tenant | if . == "" then null else . end) as $tenant
        | def same: (.resolved | not) and .title == $title and .tenant == $tenant;
        if any(.[]; same) then map(if same then .message = $message else . end)
        else . + [{id: $id, severity: $severity, title: $title, message: $message,
                   timestamp: (now | todate), resolved: false, resolved_at: null, tenant: $tenant}]
        end' || return 1
    
    alert_get "${alert_id}" >/dev/null || return 0
    
    log_warn "alerts" "Alert created: ${title}" "${tenant}" "{\"alert_id\":\"${alert_id}\",\"severity\":\"${severity}\"}"
    
    if [ "${severity}" != "${ALERT_SEVERITY_INFO}" ]; then
        if [ "${EMAIL_ENABLED:-false}" = "true" ]; then
            alert_send_email "${alert_id}" || true
        fi
        
        if [ "${WEBHOOK_ENABLED:-false}" = "true" ]; then
            alert_send_webhook "${alert_id}" "${WEBHOOK_URL:-}" || true
        fi
    fi
    
    echo "${alert_id}"
}

# Closes open alerts of a tenant ("" for the system) once the problem is over.
# Without a title it closes all of them.
alert_resolve() {
    local tenant="$1"
    local title="${2:-}"
    
    [ -s "${ALERTS_HISTORY}" ] || return 0
    
    _alert_update --arg title "${title}" --arg tenant "${tenant}" '
        map(if (.resolved | not) and (.tenant // "") == $tenant and ($title == "" or .title == $title)
            then .resolved = true | .resolved_at = (now | todate) else . end)'
}

alert_send_email() {
    local alert_id="$1"
    
    if [ -z "${EMAIL_TO:-}" ]; then
        log_error "alerts" "Email alerts are enabled, but no recipient is set"
        return 1
    fi
    
    if ! command -v mail >/dev/null 2>&1; then
        log_error "alerts" "Cannot send email alerts, the mail command is missing"
        return 1
    fi
    
    local alert
    alert=$(alert_get "${alert_id}") || return 1
    
    local subject
    subject=$(jq -r '"[CachePilot] \(.severity): \(.title)" + (if .tenant then " (\(.tenant))" else "" end)' <<< "${alert}")
    
    if jq -r '"CachePilot Alert

Severity: \(.severity)
Alert ID: \(.id)
Time: \(.timestamp)
Tenant: \(.tenant // "N/A")

Title: \(.title)

Message:
\(.message)

---
This is an automated alert from CachePilot."' <<< "${alert}" | mail -s "${subject}" -r "${EMAIL_FROM}" "${EMAIL_TO}"; then
        log_info "alerts" "Email notification sent" "" "{\"alert_id\":\"${alert_id}\"}"
    else
        log_error "alerts" "Failed to send email notification" "" "{\"alert_id\":\"${alert_id}\"}"
        return 1
    fi
}

alert_send_webhook() {
    local alert_id="$1"
    local webhook_url="$2"
    
    if [ -z "${webhook_url}" ]; then
        log_error "alerts" "Webhook alerts are enabled, but no URL is set"
        return 1
    fi
    
    local alert
    alert=$(alert_get "${alert_id}") || return 1
    
    if curl -fsS -m 10 -o /dev/null -H "Content-Type: application/json" --data-binary @- "${webhook_url}" <<< "${alert}"; then
        log_info "alerts" "Webhook notification sent" "" "{\"alert_id\":\"${alert_id}\"}"
    else
        log_error "alerts" "Failed to send webhook notification" "" "{\"alert_id\":\"${alert_id}\"}"
        return 1
    fi
}

alert_list() {
    local severity_filter="${1:-}"
    local tenant_filter="${2:-}"
    local resolved_filter="${3:-all}"
    
    if [ ! -s "${ALERTS_HISTORY}" ]; then
        echo "[]"
        return 0
    fi
    
    jq --arg severity "${severity_filter}" --arg tenant "${tenant_filter}" --arg resolved "${resolved_filter}" '
        map(select(($severity == "" or .severity == $severity)
            and ($tenant == "" or .tenant == $tenant)
            and ($resolved == "all" or (.resolved | tostring) == $resolved)))' "${ALERTS_HISTORY}"
}

alert_get() {
    jq -ce --arg id "$1" '.[] | select(.id == $id)' "${ALERTS_HISTORY}"
}

alert_cleanup() {
    local days_to_keep="${1:-30}"
    
    [ -s "${ALERTS_HISTORY}" ] || return 0
    
    log_info "alerts" "Removing alerts resolved more than ${days_to_keep} days ago"
    
    _alert_update --argjson days "${days_to_keep}" '
        (now - $days * 86400 | todate) as $cutoff
        | map(select((.resolved | not) or (.resolved_at // "") > $cutoff))'
}
