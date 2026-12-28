#!/usr/bin/env bash
#
# CachePilot - Uninstallation Script
#
# Removes CachePilot and optionally data with safety mechanisms
# for Git repository and backup creation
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
echo "CachePilot v2.1.2-Beta Uninstallation"
echo "========================================"
echo ""

if [[ $EUID -ne 0 ]]; then
   echo -e "${RED}Error: This script must be run as root${NC}"
   exit 1
fi

INSTALL_DIR="/opt/cachepilot"

if [ ! -d "$INSTALL_DIR" ]; then
    echo -e "${RED}CachePilot not installed${NC}"
    exit 1
fi

# Check if this is a Git repository
IS_GIT_REPO=false
GIT_HAS_CHANGES=false
GIT_UNPUSHED=0
GIT_BRANCH=""

if [ -d "$INSTALL_DIR/.git" ]; then
    IS_GIT_REPO=true
    cd "$INSTALL_DIR"
    GIT_BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")
    
    # Check for uncommitted changes
    if [ -n "$(git status --porcelain 2>/dev/null)" ]; then
        GIT_HAS_CHANGES=true
    fi
    
    # Check for unpushed commits
    GIT_UNPUSHED=$(git log "origin/$GIT_BRANCH..HEAD" --oneline 2>/dev/null | wc -l || echo "0")
fi

# Display what will be removed
echo -e "${YELLOW}This will remove:${NC}"
echo "  • Application files ($INSTALL_DIR)"
if [ "$IS_GIT_REPO" = true ]; then
    echo "  • Git repository (branch: $GIT_BRANCH)"
    if [ "$GIT_HAS_CHANGES" = true ]; then
        echo -e "    ${YELLOW}⚠ Contains uncommitted changes, only the backup archive keeps them${NC}"
    fi
    if [ "$GIT_UNPUSHED" -gt 0 ]; then
        echo -e "    ${YELLOW}⚠ Contains $GIT_UNPUSHED unpushed commit(s), only the backup archive keeps them${NC}"
    fi
fi
echo "  • System symlinks, cron jobs, services"
echo ""

# Check for data
HAS_OLD_DATA=false
HAS_NEW_DATA=false

if [ -d "$INSTALL_DIR/data" ] && [ "$(ls -A $INSTALL_DIR/data 2>/dev/null)" ]; then
    HAS_OLD_DATA=true
    echo "Data found: $INSTALL_DIR/data/"
fi

if [ -d "/var/cachepilot" ] && [ "$(ls -A /var/cachepilot 2>/dev/null)" ]; then
    HAS_NEW_DATA=true
    echo "Data found: /var/cachepilot/, /var/log/cachepilot/"
fi

# Backup Option
echo ""
read -p "Create backup archive before uninstalling? (Y/n): " CREATE_BACKUP
CREATE_BACKUP=${CREATE_BACKUP:-Y}

BACKUP_FILE=""
if [[ "$CREATE_BACKUP" =~ ^[Yy]$ ]]; then
    BACKUP_FILE="/root/cachepilot-backup-$(date +%Y%m%d_%H%M%S).tar.gz"
fi

# Data Removal Option
echo ""
if [ "$HAS_OLD_DATA" = true ] || [ "$HAS_NEW_DATA" = true ]; then
    read -p "Remove all tenant data and backups? (y/N): " REMOVE_DATA
    REMOVE_DATA=${REMOVE_DATA:-N}
    
    if [[ "$REMOVE_DATA" =~ ^[Yy]$ ]]; then
        echo ""
        echo -e "${RED}WARNING: All data will be PERMANENTLY DELETED!${NC}"
        read -p "Type 'DELETE' to confirm: " CONFIRM
        if [ "$CONFIRM" != "DELETE" ]; then
            REMOVE_DATA="N"
        fi
    fi
else
    REMOVE_DATA="N"
fi

# Final Confirmation
echo ""
echo -e "${YELLOW}Summary:${NC}"
echo "  • Remove application: Yes"
if [ "$IS_GIT_REPO" = true ]; then
    echo "  • Remove Git repository: Yes"
fi
if [[ "$CREATE_BACKUP" =~ ^[Yy]$ ]]; then
    echo "  • Create backup: Yes ($BACKUP_FILE)"
fi
if [[ "$REMOVE_DATA" =~ ^[Yy]$ ]]; then
    echo "  • Remove data: Yes (PERMANENT)"
else
    echo "  • Remove data: No (preserved)"
fi
echo ""
read -p "Proceed with uninstallation? (y/N): " PROCEED
if [[ ! "$PROCEED" =~ ^[Yy]$ ]]; then
    echo "Cancelled."
    exit 0
fi

echo ""

if [[ "$CREATE_BACKUP" =~ ^[Yy]$ ]]; then
    echo -e "${BLUE}[1/8]${NC} Creating backup archive..."
    
    # Memory-only tenants have no data on disk until a backup writes it
    for dir in /var/cachepilot/tenants/*/; do
        tenant=$(basename "$dir")
        [ "$(docker inspect -f '{{.State.Running}}' "redis-$tenant" 2>/dev/null)" = "true" ] || continue
        if ! "$INSTALL_DIR/cli/cachepilot" backup "$tenant" > /dev/null; then
            echo -e "${RED}✗${NC} Backup of tenant $tenant failed. Nothing was removed."
            exit 1
        fi
    done
    
    BACKUP_ITEMS=()
    for item in opt/cachepilot etc/cachepilot var/cachepilot var/log/cachepilot; do
        [ -d "/$item" ] && BACKUP_ITEMS+=("$item")
    done
    
    # Exit code 1 only means that a file changed while it was read
    status=0
    (umask 077; tar -czf "$BACKUP_FILE" --exclude=opt/cachepilot/frontend/node_modules -C / "${BACKUP_ITEMS[@]}") || status=$?
    if [ "$status" -gt 1 ] || ! gzip -t "$BACKUP_FILE"; then
        rm -f "$BACKUP_FILE"
        echo -e "${RED}✗${NC} Backup failed. Nothing was removed."
        exit 1
    fi
    echo -e "${GREEN}✓${NC} Backup created: $BACKUP_FILE ($(du -h "$BACKUP_FILE" | cut -f1))"
    echo ""
fi

echo -e "${BLUE}[2/8]${NC} Stopping services..."

systemctl is-active --quiet cachepilot-api.service 2>/dev/null && systemctl stop cachepilot-api.service
systemctl is-enabled --quiet cachepilot-api.service 2>/dev/null && systemctl disable cachepilot-api.service
echo -e "${GREEN}✓${NC} Services stopped"

echo -e "${BLUE}[3/8]${NC} Stopping tenants..."

if [ -x "$INSTALL_DIR/cli/cachepilot" ]; then
    for dir in /var/cachepilot/tenants/*/; do
        [ -d "$dir" ] || continue
        "$INSTALL_DIR/cli/cachepilot" stop "$(basename "$dir")" 2>/dev/null || true
    done
fi
echo -e "${GREEN}✓${NC} Tenants stopped"

echo -e "${BLUE}[4/8]${NC} Removing system files..."
[ -f "/etc/systemd/system/cachepilot-api.service" ] && rm /etc/systemd/system/cachepilot-api.service && systemctl daemon-reload
[ -f "/etc/cron.d/cachepilot" ] && rm /etc/cron.d/cachepilot
[ -f "/etc/logrotate.d/cachepilot" ] && rm /etc/logrotate.d/cachepilot
[ -L "/usr/local/bin/cachepilot" ] && rm /usr/local/bin/cachepilot
echo -e "${GREEN}✓${NC} System files removed"

echo -e "${BLUE}[5/8]${NC} Removing nginx configuration..."
rm -f /etc/nginx/sites-{enabled,available}/{redis-manager,cachepilot-internal} \
    /etc/nginx/sites-available/redis-manager.before-cachepilot-setup /etc/nginx/snippets/cachepilot-headers.conf
if command -v nginx > /dev/null && nginx -t 2>/dev/null; then
    systemctl reload nginx 2>/dev/null || true
fi
echo -e "${GREEN}✓${NC} nginx configuration removed"

echo -e "${BLUE}[6/8]${NC} Removing application..."

if [[ "$REMOVE_DATA" =~ ^[Yy]$ ]]; then
    # Full removal including data
    rm -rf "$INSTALL_DIR"
    [ -d "/var/cachepilot" ] && rm -rf /var/cachepilot
    [ -d "/var/log/cachepilot" ] && rm -rf /var/log/cachepilot
    [ -d "/etc/cachepilot" ] && rm -rf /etc/cachepilot
    echo -e "${GREEN}✓${NC} All files and data removed"
else
    # Remove only application files, preserve data
    rm -rf "$INSTALL_DIR"/{cli,api,frontend,install,scripts,docs,config,tests,venv,.github} 2>/dev/null || true
    rm -f "$INSTALL_DIR"/{README.md,LICENSE,CHANGELOG.md,CONTRIBUTING.md,requirements-dev.txt} 2>/dev/null || true
    rm -f "$INSTALL_DIR"/.cachepilot-branch 2>/dev/null || true
    rm -rf "$INSTALL_DIR/.git" 2>/dev/null || true
    rm -f "$INSTALL_DIR/.gitignore" 2>/dev/null || true
    echo -e "${GREEN}✓${NC} Application removed (data preserved)"
fi

echo -e "${BLUE}[7/8]${NC} Cleaning up empty directories..."
# Remove empty directories
[ -d "$INSTALL_DIR" ] && [ -z "$(ls -A $INSTALL_DIR 2>/dev/null)" ] && rmdir "$INSTALL_DIR" 2>/dev/null || true
echo -e "${GREEN}✓${NC} Cleanup complete"

echo ""
echo "========================================"
echo -e "${GREEN}✓ Uninstallation Complete${NC}"
echo "========================================"
echo ""

# Show what was preserved
if [[ ! "$REMOVE_DATA" =~ ^[Yy]$ ]] && { [ "$HAS_OLD_DATA" = true ] || [ "$HAS_NEW_DATA" = true ]; }; then
    echo -e "${BLUE}Data Preserved:${NC}"
    [ "$HAS_OLD_DATA" = true ] && echo "  • $INSTALL_DIR/data/"
    [ "$HAS_NEW_DATA" = true ] && {
        echo "  • /var/cachepilot/"
        echo "  • /var/log/cachepilot/"
        echo "  • /etc/cachepilot/"
    }
    echo ""
    echo "To remove manually:"
    [ "$HAS_OLD_DATA" = true ] && echo "  rm -rf $INSTALL_DIR/data"
    [ "$HAS_NEW_DATA" = true ] && echo "  rm -rf /var/cachepilot /var/log/cachepilot /etc/cachepilot"
    echo ""
fi

# Show backup location
if [ -n "$BACKUP_FILE" ] && [ -f "$BACKUP_FILE" ]; then
    echo -e "${BLUE}Backup:${NC}"
    echo "  Location: $BACKUP_FILE"
    echo "  To restore: tar -xzf $BACKUP_FILE -C /"
    echo ""
fi

echo "To reinstall CachePilot:"
echo "  git clone https://github.com/MSRV-Digital/CachePilot.git"
echo "  cd CachePilot"
echo "  sudo ./install/install.sh"
echo ""
