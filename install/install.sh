#!/usr/bin/env bash
#
# CachePilot - Installation Script
#
# Interactive installation script that sets up the CachePilot system
# with automatic configuration, dependency checks, and initialization.
#
# Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
# Version: 2.1.2-Beta
# License: MIT
#

set -euo pipefail

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
BLUE='\033[0;34m'
NC='\033[0m'

echo "========================================"
echo "CachePilot v2.1.2-Beta Installation"
echo "========================================"
echo ""

if [[ $EUID -ne 0 ]]; then
   echo -e "${RED}Error: This script must be run as root${NC}"
   exit 1
fi

INSTALL_DIR="/opt/cachepilot"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "Installation will use Git-based deployment"
echo "Repository: https://github.com/MSRV-Digital/CachePilot"
echo "Target directory: $INSTALL_DIR"
echo ""

echo "=================================================="
echo -e "${RED}⚠️  SYSTEM-WIDE INSTALLATION WARNING${NC}"
echo "=================================================="
echo ""
echo -e "${YELLOW}This installation will modify your system:${NC}"
echo ""
echo "  • Package installation (Node.js, nginx, certbot, Python packages)"
echo "  • System services (cachepilot-api, nginx, cron jobs)"
echo "  • File system changes ($INSTALL_DIR, /etc/cachepilot, /usr/local/bin/cachepilot)"
echo "  • Network ports (80, 443, 8000)"
echo "  • Docker containers for Redis tenants"
echo ""
echo -e "${RED}Note:${NC} Existing nginx configurations may be affected"
echo ""
read -p "Type 'yes' to proceed: " CONTINUE

if [ "$CONTINUE" != "yes" ]; then
    echo "Installation cancelled."
    exit 0
fi

echo ""

echo -e "${BLUE}[0/10]${NC} Cloning CachePilot from Git..."

# Use git-setup.sh to handle Git-based installation
if [ -x "$SCRIPT_DIR/install/scripts/git-setup.sh" ]; then
    # Select branch
    echo ""
    echo "Select installation branch:"
    echo "  1) main    - Stable releases (recommended)"
    echo "  2) develop - Beta versions"
    read -p "Choice [1]: " BRANCH_CHOICE
    
    case $BRANCH_CHOICE in
        2) GIT_BRANCH="develop" ;;
        *) GIT_BRANCH="main" ;;
    esac
    
    bash "$SCRIPT_DIR/install/scripts/git-setup.sh" install "$GIT_BRANCH"
    
    if [ $? -ne 0 ]; then
        echo -e "${RED}Git installation failed${NC}"
        exit 1
    fi
    
    # Switch to the newly cloned installation directory
    SCRIPT_DIR="$INSTALL_DIR"
    echo -e "${GREEN}✓${NC} Switched to installation directory: $INSTALL_DIR"
else
    echo -e "${RED}Error: git-setup.sh not found${NC}"
    exit 1
fi
echo ""

echo -e "${BLUE}[0.5/10]${NC} Setting up configuration..."

mkdir -p "/etc/cachepilot"

# Running the installer again must not replace settings that are in use
for config in "$INSTALL_DIR"/config/*.yaml; do
    target="/etc/cachepilot/$(basename "$config")"
    [ -e "$target" ] || cp "$config" "$target"
done
echo -e "${GREEN}✓${NC} Configuration files ready"

chmod 755 "/etc/cachepilot"
chmod 640 "/etc/cachepilot"/*.yaml 2>/dev/null || true
echo -e "${GREEN}✓${NC} Permissions set"

echo -e "${BLUE}[1/8]${NC} Installing system dependencies..."
if [ -x "$SCRIPT_DIR/install/scripts/install-deps.sh" ]; then
    bash "$SCRIPT_DIR/install/scripts/install-deps.sh"
else
    echo -e "${RED}Error: install-deps.sh not found${NC}"
    exit 1
fi

if [ $? -ne 0 ]; then
    echo -e "${RED}Dependency installation failed.${NC}"
    exit 1
fi
echo ""

if [ -x "$SCRIPT_DIR/install/scripts/check-deps.sh" ]; then
    bash "$SCRIPT_DIR/install/scripts/check-deps.sh"
fi
echo ""

echo -e "${BLUE}[2/8]${NC} Creating directory structure..."
if [ -x "$SCRIPT_DIR/install/scripts/setup-dirs.sh" ]; then
    bash "$SCRIPT_DIR/install/scripts/setup-dirs.sh"
else
    echo -e "${RED}Error: setup-dirs.sh not found${NC}"
    exit 1
fi

echo ""

# Step 3: Set permissions (files already cloned from Git)
echo -e "${BLUE}[3/8]${NC} Setting file permissions..."

chmod +x "$INSTALL_DIR/cli/cachepilot"
chmod +x "$INSTALL_DIR/cli/lib"/*.sh 2>/dev/null || true
chmod +x "$INSTALL_DIR/scripts"/*.sh 2>/dev/null || true
chmod +x "$INSTALL_DIR/install/scripts"/*.sh 2>/dev/null || true

echo -e "${GREEN}✓${NC} Permissions set"
echo ""

# Step 4: Create symlink
echo -e "${BLUE}[4/8]${NC} Creating system symlink..."
if [ -L /usr/local/bin/cachepilot ]; then
    rm /usr/local/bin/cachepilot
fi
ln -sf "$INSTALL_DIR/cli/cachepilot" /usr/local/bin/cachepilot
echo -e "${GREEN}✓${NC} Symlink created: /usr/local/bin/cachepilot → $INSTALL_DIR/cli/cachepilot"
echo ""

# Step 5: Initialize configuration
echo -e "${BLUE}[5/8]${NC} Initializing configuration..."

if [ ! -f "/etc/cachepilot/system.yaml" ]; then
    echo -e "${RED}✗${NC} Configuration not found"
    exit 1
fi

SYSTEM_YAML="/etc/cachepilot/system.yaml"

get_network() {
    awk -v key="$1:" '$1 == key {gsub(/["\047]/, "", $2); print $2; exit}' "$SYSTEM_YAML"
}

# Asks until the answer is a plain IP address or host name
ask_address() {
    local prompt="$1" default="$2" answer
    while true; do
        read -p "$prompt [$default]: " answer
        answer=${answer:-$default}
        [[ "$answer" =~ ^[A-Za-z0-9.-]+$ ]] && break
        echo "Please enter an IP address or host name." >&2
    done
    echo "$answer"
}

CURRENT_INTERNAL=$(get_network internal_ip)
if [[ -z "$CURRENT_INTERNAL" || "$CURRENT_INTERNAL" == "localhost" ]]; then
    CURRENT_INTERNAL=$(ip -4 route get 1.1.1.1 2>/dev/null | grep -oP 'src \K[0-9.]+' || true)
fi
CURRENT_PUBLIC=$(get_network public_ip)

echo ""
echo "Internal IP: the address of this server that Redis listens on."
echo "  • Use the address in your private network, e.g. 10.0.0.5"
echo "  • 127.0.0.1 allows connections from this server only"
echo "  • 0.0.0.0 listens on all addresses. Protect the ports with a firewall."
while true; do
    INTERNAL_IP=$(ask_address "Internal IP" "${CURRENT_INTERNAL:-127.0.0.1}")
    [[ "$INTERNAL_IP" =~ ^[0-9]+(\.[0-9]+){3}$ ]] && break
    echo "Docker needs an IP address here, not a host name."
done
echo ""
echo "Public IP or domain: used in links for customers, e.g. to RedisInsight."
PUBLIC_IP=$(ask_address "Public IP or domain" "${CURRENT_PUBLIC:-localhost}")

sed -i -e "s/^  internal_ip: .*/  internal_ip: $INTERNAL_IP/" \
    -e "s/^  public_ip: .*/  public_ip: $PUBLIC_IP/" "$SYSTEM_YAML"
echo -e "${GREEN}✓${NC} Configuration updated"
echo ""

echo -e "${BLUE}[6/9]${NC} Setting up log rotation..."
if [ -x "$INSTALL_DIR/install/scripts/setup-logrotate.sh" ]; then
    bash "$INSTALL_DIR/install/scripts/setup-logrotate.sh"
else
    echo -e "${RED}Error: setup-logrotate.sh not found${NC}"
    exit 1
fi
echo ""

# Step 7: Setup cron jobs
echo -e "${BLUE}[7/10]${NC} Setting up cron jobs..."
if [ -x "$INSTALL_DIR/install/scripts/setup-cron.sh" ]; then
    bash "$INSTALL_DIR/install/scripts/setup-cron.sh"
else
    echo -e "${RED}Error: setup-cron.sh not found${NC}"
    exit 1
fi
echo ""

# Step 7.5: Optional Network Tuning
echo -e "${BLUE}[7.5/10]${NC} Network Performance Tuning (Optional)..."
echo ""
echo "Apply system-level network optimizations for maximum Redis performance?"
echo "  • Higher connection capacity (65k connections)"
echo "  • Lower latency (tcp-nodelay, optimized timeouts)"
echo "  • Better throughput (optimized TCP buffers)"
echo "  • Disables Transparent Huge Pages (THP)"
echo ""
read -p "Apply network tuning? (Y/n): " APPLY_TUNING
APPLY_TUNING=${APPLY_TUNING:-Y}

if [[ "$APPLY_TUNING" =~ ^[Yy]$ ]]; then
    if [ -x "$INSTALL_DIR/install/scripts/setup-network-tuning.sh" ]; then
        bash "$INSTALL_DIR/install/scripts/setup-network-tuning.sh"
        TUNING_APPLIED=true
    else
        echo -e "${YELLOW}⚠${NC} Network tuning script not found, skipping"
        TUNING_APPLIED=false
    fi
else
    echo "Network tuning skipped (can be applied later with: sudo bash $INSTALL_DIR/install/scripts/setup-network-tuning.sh)"
    TUNING_APPLIED=false
fi
echo ""

# Step 8: Setup REST API
echo -e "${BLUE}[8/10]${NC} REST API Setup..."
read -p "Install REST API? (Y/n): " INSTALL_API
INSTALL_API=${INSTALL_API:-Y}

if [[ "$INSTALL_API" =~ ^[Yy]$ ]]; then
    if [ -x "$INSTALL_DIR/install/scripts/setup-api.sh" ]; then
        bash "$INSTALL_DIR/install/scripts/setup-api.sh"
        API_INSTALLED=true
    else
        echo -e "${RED}Error: setup-api.sh not found${NC}"
        exit 1
    fi
else
    API_INSTALLED=false
fi
echo ""

echo -e "${BLUE}[9/10]${NC} Server Configuration..."

SERVER_DOMAIN=$(ask_address "Domain or IP of the web interface" "${PUBLIC_IP/127.0.0.1/localhost}")

read -p "Use SSL/HTTPS? (y/N): " USE_SSL
USE_SSL=${USE_SSL:-N}

if [[ "$USE_SSL" =~ ^[Yy]$ ]]; then
    SERVER_URL="https://$SERVER_DOMAIN"
else
    SERVER_URL="http://$SERVER_DOMAIN"
fi

sed -i "s|\"http://localhost\"|\"$SERVER_URL\"|" /etc/cachepilot/api.yaml

if [[ "$SERVER_DOMAIN" != "localhost" ]]; then
    sed -i "s/^  server_url: .*/  server_url: $SERVER_DOMAIN/" "/etc/cachepilot/system.yaml"
fi

# The API reads its settings only at startup
[ "$API_INSTALLED" = false ] || systemctl try-restart cachepilot-api.service
echo ""

echo -e "${BLUE}[10/10]${NC} Frontend Setup..."

read -p "Install Frontend with nginx? (Y/n): " INSTALL_FRONTEND
INSTALL_FRONTEND=${INSTALL_FRONTEND:-Y}

if [[ "$INSTALL_FRONTEND" =~ ^[Yy]$ ]]; then
    if [ -x "$INSTALL_DIR/install/scripts/setup-frontend.sh" ]; then
        bash "$INSTALL_DIR/install/scripts/setup-frontend.sh"
        FRONTEND_INSTALLED=true
    else
        FRONTEND_INSTALLED=false
    fi
    
    if [ "$FRONTEND_INSTALLED" = true ] && [ -x "$INSTALL_DIR/install/scripts/setup-nginx.sh" ]; then
        bash "$INSTALL_DIR/install/scripts/setup-nginx.sh" "$SERVER_DOMAIN" "$USE_SSL"
        NGINX_INSTALLED=true
    else
        NGINX_INSTALLED=false
    fi
else
    FRONTEND_INSTALLED=false
    NGINX_INSTALLED=false
fi
echo ""

echo "========================================"
echo -e "${GREEN}✓ CachePilot v2.1.2-Beta Installed${NC}"
echo "========================================"
echo ""
echo "Quick Start:"
echo "  cachepilot new customer01"
echo "  cachepilot list"
echo "  cachepilot health"
echo ""

if [ "$API_INSTALLED" = true ]; then
echo "API: http://localhost:8000/api/v1/ (see docs/API.md)"
fi

if [ "$FRONTEND_INSTALLED" = true ]; then
echo "Frontend: $SERVER_URL/"
fi

echo ""
echo "Configuration: /etc/cachepilot/"
echo "Logs: /var/log/cachepilot/"
echo ""
echo "Documentation: $INSTALL_DIR/README.md"
echo ""
