#!/usr/bin/env bash

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

echo "Installing system dependencies..."
echo ""

if [[ $EUID -ne 0 ]]; then
   echo -e "${RED}Error: This script must be run as root${NC}"
   exit 1
fi

if [ ! -f /etc/os-release ]; then
    echo -e "${RED}Cannot detect OS. Only Ubuntu/Debian supported.${NC}"
    exit 1
fi

. /etc/os-release

if [ "$ID" != "ubuntu" ] && [ "$ID" != "debian" ]; then
    echo -e "${RED}Unsupported OS: $ID${NC}"
    echo "Only Ubuntu and Debian are supported."
    exit 1
fi

echo "Detected OS: $NAME $VERSION"
echo ""

echo "Updating package lists..."

apt-get update -qq

PACKAGES_TO_INSTALL=()

if ! command -v docker &> /dev/null; then
    echo -e "${YELLOW}Installing docker.io...${NC}"
    PACKAGES_TO_INSTALL+=(docker.io)
fi

if ! command -v docker-compose &> /dev/null && ! docker compose version &> /dev/null; then
    # Ubuntu calls its package docker-compose-v2, the Docker repository docker-compose-plugin
    if [ "$ID" = "debian" ]; then
        COMPOSE_PACKAGE=docker-compose
    elif apt-cache show docker-compose-v2 &> /dev/null; then
        COMPOSE_PACKAGE=docker-compose-v2
    else
        COMPOSE_PACKAGE=docker-compose-plugin
    fi
    echo -e "${YELLOW}Installing ${COMPOSE_PACKAGE}...${NC}"
    PACKAGES_TO_INSTALL+=("$COMPOSE_PACKAGE")
fi

if ! command -v python3 &> /dev/null; then
    echo -e "${YELLOW}Installing python3...${NC}"
    PACKAGES_TO_INSTALL+=(python3)
fi

if ! command -v pip3 &> /dev/null; then
    echo -e "${YELLOW}Installing python3-pip...${NC}"
    PACKAGES_TO_INSTALL+=(python3-pip)
fi

if ! dpkg -l | grep -q python3-venv; then
    echo -e "${YELLOW}Installing python3-venv...${NC}"
    PACKAGES_TO_INSTALL+=(python3-venv)
fi

if ! command -v nginx &> /dev/null; then
    echo -e "${YELLOW}Installing nginx...${NC}"
    PACKAGES_TO_INSTALL+=(nginx)
fi

if ! command -v jq &> /dev/null; then
    echo -e "${YELLOW}Installing jq...${NC}"
    PACKAGES_TO_INSTALL+=(jq)
fi

if ! command -v openssl &> /dev/null; then
    echo -e "${YELLOW}Installing openssl...${NC}"
    PACKAGES_TO_INSTALL+=(openssl)
fi

if ! command -v systemctl &> /dev/null; then
    echo -e "${YELLOW}Installing systemd...${NC}"
    PACKAGES_TO_INSTALL+=(systemd)
fi

if ! command -v curl &> /dev/null; then
    echo -e "${YELLOW}Installing curl...${NC}"
    PACKAGES_TO_INSTALL+=(curl)
fi

if ! command -v zip &> /dev/null; then
    echo -e "${YELLOW}Installing zip...${NC}"
    PACKAGES_TO_INSTALL+=(zip)
fi

# Backups, certificate renewal and health checks run from cron
if ! command -v crontab &> /dev/null; then
    echo -e "${YELLOW}Installing cron...${NC}"
    PACKAGES_TO_INSTALL+=(cron)
fi

if ! command -v logrotate &> /dev/null; then
    echo -e "${YELLOW}Installing logrotate...${NC}"
    PACKAGES_TO_INSTALL+=(logrotate)
fi

if [ ${#PACKAGES_TO_INSTALL[@]} -gt 0 ]; then
    echo ""
    echo "Installing packages: ${PACKAGES_TO_INSTALL[*]}"
    echo ""
    
    # Automatic system updates may be running, wait for them up to 5 minutes
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y -qq "${PACKAGES_TO_INSTALL[@]}"
    echo -e "${GREEN}✓${NC} Required packages installed"
else
    echo -e "${GREEN}✓${NC} All required packages already installed"
fi

# CachePilot calls "docker-compose". The plugin only brings "docker compose".
if ! command -v docker-compose &> /dev/null; then
    printf '#!/bin/sh\nexec docker compose "$@"\n' > /usr/local/bin/docker-compose
    chmod 755 /usr/local/bin/docker-compose
fi

echo ""
echo "Checking Docker service..."
if systemctl is-active --quiet docker; then
    echo -e "${GREEN}✓${NC} Docker is running"
else
    echo "Starting Docker service..."
    systemctl start docker
    systemctl enable docker
    sleep 2
    if systemctl is-active --quiet docker; then
        echo -e "${GREEN}✓${NC} Docker started successfully"
    else
        echo -e "${RED}✗${NC} Failed to start Docker"
        exit 1
    fi
fi

# All tenants share this network
docker network inspect cachepilot-net &> /dev/null || docker network create cachepilot-net > /dev/null

echo ""
echo -e "${GREEN}Dependency installation complete!${NC}"
echo ""
