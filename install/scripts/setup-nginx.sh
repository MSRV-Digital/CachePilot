#!/bin/bash
#
# CachePilot - nginx Setup Script
#
# Configures nginx as reverse proxy for API and frontend
#
# Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
# Version: 2.1.2-Beta
# License: MIT
#

set -e

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
BLUE='\033[0;34m'
NC='\033[0m'

wait_for_apt_lock() {
    local max_wait=300
    local waited=0
    local check_interval=5
    local shown_details=false
    
    while fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1 || \
          fuser /var/lib/dpkg/lock >/dev/null 2>&1 || \
          fuser /var/cache/apt/archives/lock >/dev/null 2>&1; do
        
        [ $waited -eq 0 ] && echo -e "${YELLOW}⏳${NC} Waiting for package manager..."
        
        if [ $waited -ge $max_wait ]; then
            echo -e "${RED}✗${NC} Timeout (${max_wait}s)"
            return 1
        fi
        
        sleep $check_interval
        waited=$((waited + check_interval))
        [ $((waited % 30)) -eq 0 ] && echo "  Waiting... (${waited}s)"
    done
    
    [ $waited -gt 0 ] && echo -e "${GREEN}✓${NC} Lock released (${waited}s)"
    return 0
}

echo "Setting up nginx..."

BASE_DIR="/opt/cachepilot"
FRONTEND_DIST="$BASE_DIR/frontend/dist"
NGINX_SITE_AVAILABLE="/etc/nginx/sites-available/redis-manager"
NGINX_SITE_ENABLED="/etc/nginx/sites-enabled/redis-manager"

SERVER_NAME="${1:-}"
ENABLE_SSL="${2:-}"

if ! command -v nginx &> /dev/null; then
    wait_for_apt_lock || exit 1
    apt-get update -qq && apt-get install -y nginx
    echo -e "${GREEN}✓${NC} nginx installed"
fi

[ ! -d "$FRONTEND_DIST" ] && echo -e "${RED}✗${NC} Frontend not built" && exit 1

mkdir -p /var/www/html
chmod 755 /var/www/html

[ -z "$SERVER_NAME" ] && read -p "Server domain (default: localhost): " SERVER_NAME && SERVER_NAME=${SERVER_NAME:-localhost}
[ -z "$ENABLE_SSL" ] && read -p "Enable SSL? (y/N): " ENABLE_SSL && ENABLE_SSL=${ENABLE_SSL:-N}

if [[ ! "$SERVER_NAME" =~ ^[A-Za-z0-9.-]+$ ]]; then
    echo -e "${RED}✗${NC} Invalid server domain: $SERVER_NAME"
    exit 1
fi

HEADERS_FILE="/etc/nginx/snippets/cachepilot-headers.conf"
SAVED_SITE=""
if [ -f "$NGINX_SITE_AVAILABLE" ]; then
    SAVED_SITE="${NGINX_SITE_AVAILABLE}.before-cachepilot-setup"
    cp "$NGINX_SITE_AVAILABLE" "$SAVED_SITE"
fi

# Headers for the web interface. nginx drops inherited headers in a location that
# adds its own, so every location includes this file. The API sends its own.
write_headers() {
    mkdir -p "$(dirname "$HEADERS_FILE")"
    cat > "$HEADERS_FILE" << 'EOF'
add_header X-Frame-Options "SAMEORIGIN" always;
add_header X-Content-Type-Options "nosniff" always;
add_header Referrer-Policy "strict-origin-when-cross-origin" always;
add_header Permissions-Policy "geolocation=(), microphone=(), camera=()" always;
add_header Content-Security-Policy "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'self'" always;
EOF
}

# Writes the site. With a certificate and key as arguments it serves HTTPS and
# redirects HTTP, without them it serves HTTP only.
write_site() {
    local cert="${1:-}" key="${2:-}" hsts=""
    # Browsers then refuse HTTP for a year, so never with a self-signed certificate
    if [[ "$cert" == /etc/letsencrypt/* ]]; then
        hsts='add_header Strict-Transport-Security "max-age=31536000" always;'
    fi
    local acme="    location /.well-known/acme-challenge/ {
        root /var/www/html;
        try_files \$uri =404;
    }"
    local listen="    listen 80;
    server_name $SERVER_NAME;"
    
    echo "# CachePilot nginx Configuration" > "$NGINX_SITE_AVAILABLE"
    
    if [ -n "$cert" ]; then
        cat >> "$NGINX_SITE_AVAILABLE" << EOF

server {
$listen
    
$acme
    
    location / {
        return 301 https://\$host\$request_uri;
    }
}
EOF
        listen="    listen 443 ssl http2;
    server_name $SERVER_NAME;
    
    ssl_certificate $cert;
    ssl_certificate_key $key;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers HIGH:!aNULL:!MD5;
    ssl_prefer_server_ciphers on;
    ssl_session_cache shared:SSL:10m;
    ssl_session_timeout 10m;"
    fi
    
    cat >> "$NGINX_SITE_AVAILABLE" << EOF

server {
$listen
    
    root $FRONTEND_DIST;
    
$acme
    
    # File names in assets/ change with their content, so browsers can keep them
    location /assets/ {
        include $HEADERS_FILE;
        $hsts
        add_header Cache-Control "public, max-age=31536000, immutable";
        access_log off;
        try_files \$uri =404;
    }
    
    location / {
        include $HEADERS_FILE;
        $hsts
        add_header Cache-Control "no-cache";
        try_files \$uri /index.html;
    }
    
    location /api/ {
        proxy_pass http://127.0.0.1:8000;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        
        # Longer than the API's own limit of 115s, so its error message arrives
        proxy_connect_timeout 10s;
        proxy_send_timeout 130s;
        proxy_read_timeout 130s;
    }
    
    gzip on;
    gzip_vary on;
    gzip_min_length 1024;
    gzip_proxied any;
    gzip_types text/plain text/css text/javascript application/javascript application/json image/svg+xml;
    
    access_log /var/log/nginx/cachepilot-access.log;
    error_log /var/log/nginx/cachepilot-error.log;
}
EOF
}

# A broken configuration must not stay, or nginx fails at the next reboot.
activate_site() {
    ln -sf "$NGINX_SITE_AVAILABLE" "$NGINX_SITE_ENABLED"
    
    if ! nginx -t; then
        echo -e "${RED}✗${NC} Invalid nginx configuration, the old one stays active"
        if [ -n "$SAVED_SITE" ]; then
            cp "$SAVED_SITE" "$NGINX_SITE_AVAILABLE"
        else
            rm -f "$NGINX_SITE_ENABLED" "$NGINX_SITE_AVAILABLE"
        fi
        exit 1
    fi
    systemctl enable nginx
    systemctl reload-or-restart nginx
}

self_signed_site() {
    local cert="/etc/ssl/certs/cachepilot-$SERVER_NAME.crt"
    local key="/etc/ssl/private/cachepilot-$SERVER_NAME.key"
    
    if [ ! -f "$cert" ] || [ ! -f "$key" ]; then
        (umask 077; openssl req -x509 -nodes -days 1095 -newkey rsa:2048 -keyout "$key" -out "$cert" \
            -subj "/O=CachePilot/CN=$SERVER_NAME" 2>/dev/null)
        chmod 644 "$cert"
    fi
    write_site "$cert" "$key"
    activate_site
    echo -e "${YELLOW}⚠${NC} Using a self-signed certificate, browsers will show a warning"
    echo "  Run this script again to request a certificate from Let's Encrypt"
}

write_headers

# The API listens on localhost only. Other servers reach it through this site. With
# localhost or 0.0.0.0 as internal IP it would take the port the API itself uses.
INTERNAL_IP=$(awk '$1 == "internal_ip:" {gsub(/["\047]/, "", $2); print $2; exit}' /etc/cachepilot/system.yaml)
if [[ "$INTERNAL_IP" =~ ^[0-9.]+$ && "$INTERNAL_IP" != 127.* && "$INTERNAL_IP" != "0.0.0.0" ]]; then
    sed "s/__INTERNAL_IP__/$INTERNAL_IP/" "$BASE_DIR/install/nginx/cachepilot-internal.conf" \
        > /etc/nginx/sites-available/cachepilot-internal
    ln -sf /etc/nginx/sites-available/cachepilot-internal /etc/nginx/sites-enabled/cachepilot-internal
else
    rm -f /etc/nginx/sites-enabled/cachepilot-internal
fi

LE_DIR="/etc/letsencrypt/live/$SERVER_NAME"

if [[ ! "$ENABLE_SSL" =~ ^[Yy]$ ]]; then
    write_site
    activate_site
elif [ -f "$LE_DIR/fullchain.pem" ]; then
    echo "Using the existing Let's Encrypt certificate of $SERVER_NAME"
    write_site "$LE_DIR/fullchain.pem" "$LE_DIR/privkey.pem"
    activate_site
else
    read -p "Email for Let's Encrypt (or Enter for a self-signed certificate): " LE_EMAIL
    
    if [ -z "$LE_EMAIL" ]; then
        self_signed_site
    else
        if ! command -v certbot &> /dev/null; then
            wait_for_apt_lock || exit 1
            apt-get update -qq && apt-get install -y certbot
        fi
        
        # Let's Encrypt checks the domain over HTTP
        write_site
        activate_site
        if certbot certonly --webroot -w /var/www/html -d "$SERVER_NAME" --non-interactive --agree-tos \
            --email "$LE_EMAIL" --deploy-hook "systemctl reload nginx"; then
            write_site "$LE_DIR/fullchain.pem" "$LE_DIR/privkey.pem"
            activate_site
        else
            echo -e "${YELLOW}⚠${NC} Let's Encrypt did not issue a certificate, see the message above"
            self_signed_site
        fi
    fi
fi

SCHEME=http
[[ ! "$ENABLE_SSL" =~ ^[Yy]$ ]] || SCHEME=https
echo -e "${GREEN}✓${NC} nginx configured: $SCHEME://$SERVER_NAME/"
