#!/usr/bin/env bash
#
# CachePilot - Certificate Management Library
#
# Manages TLS certificates for Redis instances, including CA generation,
# tenant certificate creation, renewal, and expiration checks.
#
# Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
# Company: MSRV Digital
# Version: 2.1.2-Beta
# License: MIT
# Repository: https://github.com/MSRV-Digital/CachePilot
#
# Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
#

# Certificate subject from system.yaml. A slash would start a new field.
cert_subject() {
    echo "/C=${CERT_COUNTRY:-DE}/ST=${CERT_STATE:-Bavaria}/L=${CERT_CITY:-Munich}/O=${ORGANIZATION//\//-}/CN=$1"
}

generate_ca() {
    mkdir -p "${CA_DIR}"
    chmod 700 "${CA_DIR}" 2>/dev/null || true
    
    local ca_key="${CA_DIR}/ca.key"
    local ca_cert="${CA_DIR}/ca.crt"
    
    (umask 077; openssl genrsa -out "$ca_key" 4096)
    openssl req -new -x509 -days 3650 -key "$ca_key" -out "$ca_cert" \
        -subj "$(cert_subject Redis-CA)"
    
    chmod 600 "$ca_key"
    chmod 644 "$ca_cert"
}

# Fails without touching the old files if any step goes wrong, because a new key
# next to an old certificate stops Redis at its next start.
generate_tenant_cert() {
    local tenant="$1"
    local certs_dir="${TENANTS_DIR}/${tenant}/certs"
    local new="${certs_dir}/.new"
    local ca_key="${CA_DIR}/ca.key"
    local ca_cert="${CA_DIR}/ca.crt"
    
    if [[ ! -f "$ca_cert" && ! -f "$ca_key" ]]; then
        log_info "certs" "CA certificate not found, generating new CA..." "$tenant"
        generate_ca
    elif [[ ! -f "$ca_cert" || ! -f "$ca_key" ]]; then
        error "ca.crt or ca.key is missing in ${CA_DIR}. Restore it from a backup: a new CA would break every existing client."
    fi
    
    rm -rf "$new"
    mkdir -p "$new"
    
    # Handover files tell clients to connect to the internal IP and verify the
    # name, so the certificate has to list that address.
    local alt_names="DNS:${tenant}.redis,DNS:localhost,IP:127.0.0.1"
    if [[ "${INTERNAL_IP:-}" =~ ^[0-9.]+$ ]]; then
        alt_names+=",IP:${INTERNAL_IP}"
    fi
    
    cat > "$new/ext.cnf" << EOF
basicConstraints=CA:FALSE
subjectKeyIdentifier=hash
authorityKeyIdentifier=keyid,issuer
subjectAltName=${alt_names}
EOF
    
    openssl genrsa -out "$new/redis.key" 2048 &&
        openssl req -new -key "$new/redis.key" -out "$new/redis.csr" -subj "$(cert_subject "${tenant}.redis")" &&
        openssl x509 -req -in "$new/redis.csr" -CA "$ca_cert" -CAkey "$ca_key" \
            -CAcreateserial -out "$new/redis.crt" -days "${CERT_VALIDITY_DAYS:-1095}" \
            -extfile "$new/ext.cnf" &&
        cp "$ca_cert" "$new/ca.crt" &&
        chmod 644 "$new/redis.key" "$new/redis.crt" "$new/ca.crt" &&
        mv "$new/redis.key" "$new/redis.crt" "$new/ca.crt" "$certs_dir/" || {
            rm -rf "$new"
            warn "Could not create a certificate for tenant: $tenant"
            return 1
        }
    
    rm -rf "$new"
}

# Prints the days left and the expiry date of a certificate.
cert_expiry() {
    local expiry now
    if ! expiry=$(openssl x509 -in "$1" -noout -enddate 2>/dev/null); then
        echo "0 unreadable"
        return
    fi
    expiry=$(date -d "${expiry#*=}" +%s)
    printf -v now '%(%s)T' -1
    printf '%s %(%Y-%m-%d)T\n' "$(( (expiry - now) / 86400 ))" "$expiry"
}

check_cert_expiry() {
    local days_left _
    read -r days_left _ <<< "$(cert_expiry "$1")"
    echo "$days_left"
}

# The marker stays until Redis runs with the new certificate, so a failed restart
# is repeated by the next run although the new file is already valid.
renew_tenant_cert() {
    local tenant="$1"
    local pending="${TENANTS_DIR}/${tenant}/certs/.restart-pending"
    
    if [[ ! -f "$pending" ]]; then
        log "Renewing certificate for tenant: $tenant"
        generate_tenant_cert "$tenant" || return 1
        touch "$pending"
    fi
    
    log "Recreating container to apply new certificate..."
    restart_container "$tenant" || return 1
    rm -f "$pending"
    
    generate_handover "$tenant"
    success "Certificate renewed for tenant: $tenant"
}

# The certificate of the RedisInsight web page is separate and self-signed.
renew_insight_cert() {
    local tenant="$1"
    local cert="${TENANTS_DIR}/${tenant}/nginx/ssl/cert.pem"
    
    [[ -f "$cert" && $(check_cert_expiry "$cert") -lt 30 ]] || return 0
    log "Renewing RedisInsight certificate for tenant: $tenant"
    generate_nginx_cert "$tenant" || return 1
    if grep -qx "nginx-${tenant}" <<< "$(docker ps --format '{{.Names}}')"; then
        docker exec "nginx-${tenant}" nginx -s reload
    fi
}

renew_all_certs() {
    log "Checking certificates for all tenants..."
    
    local renewed=0 failed=0
    for tenant_dir in "${TENANTS_DIR}"/*; do
        [[ -f "$tenant_dir/config.env" ]] || continue
        local tenant=$(basename "$tenant_dir")
        
        renew_insight_cert "$tenant" || failed=$((failed + 1))
        
        if [[ -f "$tenant_dir/certs/.restart-pending" ]] ||
           [[ $(check_cert_expiry "$tenant_dir/certs/redis.crt") -lt 30 ]]; then
            if (renew_tenant_cert "$tenant"); then
                renewed=$((renewed + 1))
                alert_resolve "$tenant" "Certificate renewal failed"
            else
                failed=$((failed + 1))
                alert_create "critical" "Certificate renewal failed" \
                    "The certificate of tenant ${tenant} could not be renewed or applied" "$tenant" >/dev/null
            fi
        fi
    done
    
    if [[ $failed -gt 0 ]]; then
        error "Renewed $renewed certificate(s), $failed failed"
    elif [[ $renewed -eq 0 ]]; then
        success "All certificates are valid"
    else
        success "Renewed $renewed certificate(s)"
    fi
}

renew_expiring_certs() {
    renew_all_certs
}

check_all_certs() {
    log "Certificate Status Report"
    echo ""
    printf "%-20s %-15s %-20s\n" "TENANT" "DAYS LEFT" "EXPIRY DATE"
    printf "%-20s %-15s %-20s\n" "--------------------" "---------------" "--------------------"
    
    local ca_cert="${CA_DIR}/ca.crt"
    if [[ -f "$ca_cert" ]]; then
        printf "%-20s %-15s %-20s\n" "CA Certificate" $(cert_expiry "$ca_cert")
    fi
    
    for tenant_dir in "${TENANTS_DIR}"/*; do
        if [[ -d "$tenant_dir" ]]; then
            local tenant=$(basename "$tenant_dir")
            local cert="${tenant_dir}/certs/redis.crt"
            
            if [[ -f "$cert" ]]; then
                local days_left expiry status=""
                read -r days_left expiry <<< "$(cert_expiry "$cert")"
                
                if [[ $days_left -lt 30 ]]; then
                    status="${RED}EXPIRING SOON${NC}"
                elif [[ $days_left -lt 90 ]]; then
                    status="${YELLOW}WARNING${NC}"
                else
                    status="${GREEN}OK${NC}"
                fi
                
                printf "%-20s %-15s %-20s %b\n" "$tenant" "$days_left" "$expiry" "$status"
            fi
        fi
    done
    echo ""
}
