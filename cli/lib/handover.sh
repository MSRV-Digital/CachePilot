#!/usr/bin/env bash
#
# CachePilot - Customer Handover Package Generator
#

generate_handover() {
    local tenant="$1"
    require_tenant "$tenant"
    
    local tenant_dir="${TENANTS_DIR}/${tenant}"
    local handover_dir="${tenant_dir}/handover"
    local temp_dir="${handover_dir}/temp"
    
    load_tenant "$tenant"
    
    INSIGHT_PORT="${INSIGHT_PORT:-0}"
    SECURITY_MODE="${SECURITY_MODE:-tls-only}"
    PORT_TLS="${PORT_TLS:-${PORT:-}}"
    PORT_PLAIN="${PORT_PLAIN:-}"
    
    local insight_redis_port=6380
    [[ "$SECURITY_MODE" != "plain-only" ]] || insight_redis_port=6379
    
    rm -rf "$temp_dir"
    mkdir -p "$temp_dir"
    
    if [[ "$SECURITY_MODE" != "plain-only" ]]; then
        cp "${CA_DIR}/ca.crt" "${temp_dir}/redis-ca.pem"
    fi
    
    cat > "${temp_dir}/credentials.txt" << EOF
Redis Connection Details
========================

Security Mode: $SECURITY_MODE
Host: ${INTERNAL_IP}
Password: $PASSWORD

EOF

    case "$SECURITY_MODE" in
        "tls-only")
            cat >> "${temp_dir}/credentials.txt" << EOF
TLS Connection (Recommended):
  Port: $PORT_TLS
  Requires: CA Certificate (redis-ca.pem)
  Connection String: rediss://:$PASSWORD@${INTERNAL_IP}:$PORT_TLS
EOF
            ;;
        "dual-mode")
            cat >> "${temp_dir}/credentials.txt" << EOF
TLS Connection (Recommended):
  Port: $PORT_TLS
  Requires: CA Certificate (redis-ca.pem)
  Connection String: rediss://:$PASSWORD@${INTERNAL_IP}:$PORT_TLS

Plain-Text Connection (Alternative):
  Port: $PORT_PLAIN
  No certificate required (password only)
  Connection String: redis://:$PASSWORD@${INTERNAL_IP}:$PORT_PLAIN
  Warning: Not encrypted in transit
EOF
            ;;
        "plain-only")
            cat >> "${temp_dir}/credentials.txt" << EOF
Plain-Text Connection:
  Port: $PORT_PLAIN
  No certificate required (password only)
  Connection String: redis://:$PASSWORD@${INTERNAL_IP}:$PORT_PLAIN
  Warning: Not encrypted in transit
EOF
            ;;
    esac

    cat >> "${temp_dir}/credentials.txt" << EOF

Created: $CREATED
Tenant: $tenant

Contact:
--------
${ORGANIZATION}
${CONTACT_NAME}
Mail: ${CONTACT_EMAIL}
Web: ${CONTACT_WEB}

RedisInsight:
-------------
Status: $(if [[ -n "${INSIGHT_PORT}" ]] && [[ "${INSIGHT_PORT}" != "0" ]]; then echo "Enabled"; else echo "Disabled"; fi)
$(if [[ -n "${INSIGHT_PORT}" ]] && [[ "${INSIGHT_PORT}" != "0" ]]; then echo "Public URL: https://${SERVER_URL}:${INSIGHT_PORT}"; echo "Internal URL: https://${INTERNAL_IP}:${INSIGHT_PORT}"; echo "Username: ${INSIGHT_USER:-admin}"; echo "Password: ${INSIGHT_PASS}"; echo ""; echo "Redis Host (in RedisInsight): redis-${tenant}"; echo "Redis Port (in RedisInsight): ${insight_redis_port}"; echo "Redis Password: Use the password above"; echo "Note: Accept the self-signed certificate warning in your browser"; fi)
EOF
    
    {
        cat << EOF
# Redis Connection Setup

## Files Included

$([[ "$SECURITY_MODE" == "plain-only" ]] || echo "- redis-ca.pem - TLS CA certificate")
- credentials.txt - Connection details and password
- README.md - This file

EOF
        if [[ "$SECURITY_MODE" != "plain-only" ]]; then
            cat << EOF
## WordPress Setup (TLS)

### 1. Install Plugin
Install "Redis Object Cache" plugin from wordpress.org

### 2. Upload Certificate
\`\`\`bash
mkdir -p /var/www/html/redis
cp redis-ca.pem /var/www/html/redis/
chmod 644 /var/www/html/redis/redis-ca.pem
\`\`\`

### 3. Configure wp-config.php
\`\`\`php
define('WP_REDIS_CLIENT', 'phpredis');
define('WP_REDIS_SCHEME', 'tls');
define('WP_REDIS_HOST', '${INTERNAL_IP}');
define('WP_REDIS_PORT', $PORT_TLS);
define('WP_REDIS_PASSWORD', '$PASSWORD');
define('WP_REDIS_PREFIX', 'wp:');

\$redis_options = [
    'verify_peer' => true,
    'verify_peer_name' => true,
    'cafile' => ABSPATH . 'redis/redis-ca.pem'
];
define('WP_REDIS_SSL_CONTEXT', \$redis_options);
\`\`\`

### 4. Enable Cache
Go to WordPress Admin → Settings → Redis → Enable Object Cache

EOF
        fi
        if [[ "$SECURITY_MODE" != "tls-only" ]]; then
            cat << EOF
## WordPress Setup (Plain-Text)

Install the "Redis Object Cache" plugin from wordpress.org, then add this to
wp-config.php and enable the cache in WordPress Admin → Settings → Redis:

\`\`\`php
define('WP_REDIS_CLIENT', 'phpredis');
define('WP_REDIS_HOST', '${INTERNAL_IP}');
define('WP_REDIS_PORT', $PORT_PLAIN);
define('WP_REDIS_PASSWORD', '$PASSWORD');
define('WP_REDIS_PREFIX', 'wp:');
\`\`\`

EOF
        fi
        cat << EOF
## Troubleshooting

1. Verify phpredis extension: \`php -m | grep redis\`
2. Verify port accessibility from server
$([[ "$SECURITY_MODE" == "plain-only" ]] || echo "3. Check file permissions on redis-ca.pem")

## Support

**${ORGANIZATION}**
${CONTACT_NAME}
- Email: ${CONTACT_EMAIL}
- Web: ${CONTACT_WEB}
EOF
    } > "${temp_dir}/README.md"
    
    cd "$handover_dir"
    rm -f "${tenant}-handover.zip"
    zip -q -r "${tenant}-handover.zip" temp/
    
    rm -rf "$temp_dir"
    
    log "Handover package created: ${handover_dir}/${tenant}-handover.zip"
}
