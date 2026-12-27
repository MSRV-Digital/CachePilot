"""
CachePilot - Tenant Service

Business logic for tenant lifecycle management including creation, updates,
deletion, configuration, and operational control.

Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
Company: MSRV Digital
Version: 2.1.2-Beta
License: MIT

Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
"""

from typing import Dict, Any, Tuple
from api.utils.executor import executor
from api.config import settings
from api.models import TenantCreateRequest, TenantUpdateRequest
import os
import re
import logging
import subprocess

logger = logging.getLogger(__name__)

def format_bytes(value: int) -> str:
    """Same format as format_bytes in the CLI."""
    for size, unit in ((1024 ** 3, "GB"), (1024 ** 2, "MB"), (1024, "KB")):
        if value >= size:
            return f"{value / size:.2f}{unit}"
    return f"{value}B"

def read_redis_info(name: str, config: Dict[str, str]) -> Tuple[str, Dict[str, str]]:
    """Asks Redis directly, because the web interface polls this and the CLI needs
    several times as long. Returns the state of the tenant and the INFO values."""
    args = ["-p", "6380", "--tls", "--cacert", "/certs/ca.crt", "--cert", "/certs/redis.crt", "--key", "/certs/redis.key"]
    if config.get("SECURITY_MODE") == "plain-only":
        args = ["-p", "6379"]
    
    try:
        result = subprocess.run(
            ["docker", "exec", "-e", "REDISCLI_AUTH", f"redis-{name}", "redis-cli", *args, "INFO"],
            env={**os.environ, "REDISCLI_AUTH": config.get("PASSWORD", "")},
            capture_output=True, text=True, timeout=5
        )
    except (OSError, subprocess.TimeoutExpired) as e:
        logger.warning(f"Could not read Redis status of {name}: {type(e).__name__}")
        return "unknown", {}
    
    if "is not running" in result.stderr or "No such container" in result.stderr:
        return "stopped", {}
    info = dict(line.split(":", 1) for line in result.stdout.splitlines() if ":" in line)
    return ("running", info) if "used_memory" in info else ("unknown", {})

class TenantService:
    def __init__(self):
        """Initialize tenant service with configuration"""
        self.settings = settings
    
    def create_tenant(self, request: TenantCreateRequest) -> Dict[str, Any]:
        name = request.tenant_name
        success, stdout, stderr = executor.execute(
            "new",
            name,
            str(request.maxmemory_mb),
            str(request.docker_limit_mb),
            request.security_mode.value,
            request.persistence_mode.value
        )
        
        if success:
            return {
                "success": True,
                "message": f"Tenant {name} created successfully",
                "data": {"tenant": name}
            }
        return {
            "success": False,
            "message": "Failed to create tenant",
            "error": stderr or "Tenant creation failed"
        }
    
    def get_tenant(self, name: str) -> Dict[str, Any]:
        from pathlib import Path
        
        tenant_dir = Path(self.settings.tenants_dir) / name
        
        if not tenant_dir.exists():
            return {
                "success": False,
                "message": "Tenant not found",
                "error": f"Tenant {name} does not exist"
            }
        
        # Read config.env file for basic info
        config_file = tenant_dir / 'config.env'
        if not config_file.exists():
            return {
                "success": False,
                "message": "Tenant configuration not found",
                "error": f"Configuration file not found for tenant {name}"
            }
        
        config = {}
        with open(config_file, 'r') as f:
            for line in f:
                line = line.strip()
                if line and not line.startswith('#') and '=' in line:
                    key, value = line.split('=', 1)
                    config[key] = value
        
        status, info = read_redis_info(name, config)
        hits = int(info.get('keyspace_hits', 0))
        misses = int(info.get('keyspace_misses', 0))
        keys = re.match(r'keys=(\d+)', info.get('db0', ''))
        
        security_mode = config.get('SECURITY_MODE', 'tls-only')
        persistence_mode = config.get('PERSISTENCE_MODE', 'persistent')
        port_tls = config.get('PORT_TLS', config.get('PORT', ''))
        port_plain = config.get('PORT_PLAIN', '')
        
        tenant_data = {
            "tenant": name,
            "port": port_plain if security_mode == 'plain-only' else port_tls,
            "security_mode": security_mode,
            "persistence_mode": persistence_mode,
            "port_tls": port_tls,
            "port_plain": port_plain,
            "status": status,
            "memory_used": format_bytes(int(info['used_memory'])) if info else 'N/A',
            "clients": info.get('connected_clients', '0'),
            "keys": keys.group(1) if keys else '0',
            "uptime_seconds": int(info.get('uptime_in_seconds', 0)),
            "maxmemory": int(config.get('MAXMEMORY', '256')),
            "docker_limit": int(config.get('DOCKER_LIMIT', '512')),
            "total_commands": info.get('total_commands_processed', '0'),
            "keyspace_hits": str(hits),
            "keyspace_misses": str(misses),
            "hit_rate": f"{hits / (hits + misses) * 100:.2f}%" if hits + misses else 'N/A',
            "memory_peak": format_bytes(int(info['used_memory_peak'])) if info else 'N/A',
            "evicted_keys": info.get('evicted_keys', '0')
        }
        
        return {
            "success": True,
            "message": "Tenant status retrieved",
            "data": tenant_data
        }
    
    def list_tenants(self) -> Dict[str, Any]:
        """List all tenants by reading filesystem directly - avoids subprocess timeout"""
        from pathlib import Path
        import subprocess
        
        tenants = []
        tenants_dir = Path(self.settings.tenants_dir)
        
        # Get list of running containers quickly
        try:
            result = subprocess.run(
                ["docker", "ps", "--format", "{{.Names}}"],
                capture_output=True,
                text=True,
                timeout=5,
                check=False
            )
            running_containers = set(result.stdout.strip().split('\n')) if result.returncode == 0 else set()
        except:
            running_containers = set()
        
        for tenant_dir in sorted(tenants_dir.iterdir()):
            if not tenant_dir.is_dir():
                continue
                
            config_file = tenant_dir / 'config.env'
            if not config_file.exists():
                continue
            
            # Read config
            config = {}
            with open(config_file, 'r') as f:
                for line in f:
                    line = line.strip()
                    if line and not line.startswith('#') and '=' in line:
                        key, value = line.split('=', 1)
                        config[key] = value
            
            tenant_name = tenant_dir.name
            security_mode = config.get('SECURITY_MODE', 'tls-only')
            # A plain-only tenant can keep a reserved TLS port that is not open.
            port = config.get('PORT_PLAIN', '') if security_mode == 'plain-only' else config.get('PORT_TLS', config.get('PORT', ''))
            
            # Check if container is running
            status = "running" if f"redis-{tenant_name}" in running_containers else "stopped"
            
            tenants.append({
                "tenant": tenant_name,
                "port": port,
                "status": status,
                "security_mode": security_mode,
                "port_tls": config.get('PORT_TLS', ''),
                "port_plain": config.get('PORT_PLAIN', '')
            })
        
        return {
            "success": True,
            "message": f"Found {len(tenants)} tenants",
            "data": {"tenants": tenants}
        }
    
    def update_tenant(self, name: str, updates: TenantUpdateRequest) -> Dict[str, Any]:
        success, stdout, stderr = executor.execute(
            "set-mem",
            name,
            str(updates.maxmemory_mb),
            str(updates.docker_limit_mb)
        )
        
        if success:
            return {
                "success": True,
                "message": f"Tenant {name} updated successfully",
                "data": {"tenant": name}
            }
        return {
            "success": False,
            "message": "Failed to update tenant",
            "error": stderr or stdout
        }
    
    def delete_tenant(self, name: str, force: bool = False) -> Dict[str, Any]:
        # The CLI would wait for a typed answer
        if not force:
            return {
                "success": False,
                "message": "Failed to delete tenant",
                "error": "Deleting removes all data of the tenant. Confirm with force=true."
            }
        success, stdout, stderr = executor.execute("rm", name, "--force")
        
        if success:
            return {
                "success": True,
                "message": f"Tenant {name} deleted successfully",
                "data": {"tenant": name}
            }
        else:
            return {
                "success": False,
                "message": "Failed to delete tenant",
                "error": stderr or "Tenant deletion failed"
            }
    
    def start_tenant(self, name: str) -> Dict[str, Any]:
        success, stdout, stderr = executor.execute("start", name)
        
        if success:
            return {
                "success": True,
                "message": f"Tenant {name} started successfully",
                "data": {"tenant": name, "status": "running"}
            }
        else:
            return {
                "success": False,
                "message": "Failed to start tenant",
                "error": stderr or stdout
            }
    
    def stop_tenant(self, name: str) -> Dict[str, Any]:
        success, stdout, stderr = executor.execute("stop", name)
        
        if success:
            return {
                "success": True,
                "message": f"Tenant {name} stopped successfully",
                "data": {"tenant": name, "status": "stopped"}
            }
        else:
            return {
                "success": False,
                "message": "Failed to stop tenant",
                "error": stderr or stdout
            }
    
    def restart_tenant(self, name: str) -> Dict[str, Any]:
        success, stdout, stderr = executor.execute("restart", name)
        
        if success:
            return {
                "success": True,
                "message": f"Tenant {name} restarted successfully",
                "data": {"tenant": name, "status": "running"}
            }
        else:
            return {
                "success": False,
                "message": "Failed to restart tenant",
                "error": stderr or stdout
            }
    
    def rotate_password(self, name: str) -> Dict[str, Any]:
        success, stdout, stderr = executor.execute("rotate", name)
        
        if success:
            match = re.search(r'^New password: (\S+)$', stdout, re.MULTILINE)
            if not match:
                return {
                    "success": False,
                    "message": "Password rotated, but the new password could not be read",
                    "error": "Read it from the handover package"
                }
            new_password = match.group(1)
            return {
                "success": True,
                "message": f"Password rotated for tenant {name}",
                "data": {"tenant": name, "new_password": new_password}
            }
        else:
            return {
                "success": False,
                "message": "Failed to rotate password",
                "error": stderr or stdout
            }
    
    def get_handover_info(self, name: str) -> Dict[str, Any]:
        """Get handover information for a tenant including connection details"""
        import yaml
        from pathlib import Path
        
        # Get tenant directory using configured path
        tenants_dir = self.settings.tenants_dir
        tenant_dir = Path(tenants_dir) / name
        
        if not tenant_dir.exists():
            return {
                "success": False,
                "message": "Tenant not found",
                "error": f"Tenant {name} does not exist"
            }
        
        # Read config.env file
        config_file = tenant_dir / 'config.env'
        if not config_file.exists():
            return {
                "success": False,
                "message": "Tenant configuration not found",
                "error": f"Configuration file not found for tenant {name}"
            }
        
        config = {}
        with open(config_file, 'r') as f:
            for line in f:
                line = line.strip()
                if line and not line.startswith('#') and '=' in line:
                    key, value = line.split('=', 1)
                    config[key] = value
        
        system_config_file = Path(self.settings.config_dir) / 'system.yaml'
        internal_ip = 'localhost'
        public_ip = 'not-configured'
        server_url = ''
        public_host = public_ip
        org_name = 'Organization'
        contact_name = 'Administrator'
        contact_email = 'admin@example.com'
        contact_phone = 'not-configured'
        contact_web = 'not-configured'
        
        if system_config_file.exists():
            with open(system_config_file, 'r') as f:
                system_config = yaml.safe_load(f)
                if system_config:
                    if 'network' in system_config:
                        internal_ip = system_config['network'].get('internal_ip', internal_ip)
                        public_ip = system_config['network'].get('public_ip', public_ip)
                        server_url = system_config['network'].get('server_url', '')
                        public_host = server_url if server_url else public_ip
                    if 'organization' in system_config:
                        org_name = system_config['organization'].get('name', org_name)
                        contact_name = system_config['organization'].get('contact_name', contact_name)
                        contact_email = system_config['organization'].get('contact_email', contact_email)
                        contact_phone = system_config['organization'].get('contact_phone', contact_phone)
                        contact_web = system_config['organization'].get('contact_web', contact_web)
        
        # Load CA certificate using configured path
        ca_cert_path = Path(self.settings.ca_dir) / 'ca.crt'
        ca_certificate = ""
        if ca_cert_path.exists():
            with open(ca_cert_path, 'r') as f:
                ca_certificate = f.read()
        
        security_mode = config.get('SECURITY_MODE', 'tls-only')
        port_tls = config.get('PORT_TLS', config.get('PORT', '6379'))
        port_plain = config.get('PORT_PLAIN', '')
        password = config.get('PASSWORD', '')
        
        # WordPress configuration for TLS mode
        wp_config_tls = f"""define('WP_REDIS_CLIENT', 'phpredis');
define('WP_REDIS_SCHEME', 'tls');
define('WP_REDIS_HOST', '{internal_ip}');
define('WP_REDIS_PORT', {port_tls});
define('WP_REDIS_PASSWORD', '{password}');
define('WP_REDIS_PREFIX', 'wp:');

$redis_options = [
    'verify_peer' => true,
    'verify_peer_name' => true,
    'cafile' => ABSPATH . 'redis/redis-ca.pem'
];
define('WP_REDIS_SSL_CONTEXT', $redis_options);"""
        
        # WordPress configuration for plain-text mode
        wp_config_plain = f"""define('WP_REDIS_CLIENT', 'phpredis');
define('WP_REDIS_HOST', '{internal_ip}');
define('WP_REDIS_PORT', {port_plain});
define('WP_REDIS_PASSWORD', '{password}');
define('WP_REDIS_PREFIX', 'wp:');"""
        
        credentials_text = f"""Redis Connection Details
Tenant: {name}
Security Mode: {security_mode}
Created: {config.get('CREATED', 'N/A')}

"""
        
        if security_mode in ['tls-only', 'dual-mode'] and port_tls:
            credentials_text += f"""TLS Connection:
  Host: {internal_ip}
  Port: {port_tls}
  Password: {password}
  Requires: CA Certificate

"""
        
        if security_mode in ['dual-mode', 'plain-only'] and port_plain:
            credentials_text += f"""Plain-Text Connection:
  Host: {internal_ip}
  Port: {port_plain}
  Password: {password}
  No certificate required

"""
        
        credentials_text += f"""Memory Limits:
  Redis: {config.get('MAXMEMORY', '256')} MB
  Docker: {config.get('DOCKER_LIMIT', '512')} MB

Contact: {org_name}
Email: {contact_email}
"""
        
        status, _ = read_redis_info(name, config)
        
        handover_dir = tenant_dir / 'handover'
        handover_file = handover_dir / f'{name}-handover.zip'
        
        handover_data = {
            "tenant": name,
            "security_mode": security_mode,
            "host": internal_ip,
            "public_host": public_host,
            "public_ip": public_ip,
            "server_url": server_url,
            "password": password,
            "ca_certificate": ca_certificate,
            "status": "unknown" if status == "unknown" else status.upper(),
            "handover_package": str(handover_file) if handover_file.exists() else None,
            "credentials_text": credentials_text
        }
        
        if security_mode in ['tls-only', 'dual-mode'] and port_tls:
            handover_data["tls_connection"] = {
                "port": int(port_tls),
                "connection_string": f"rediss://:{password}@{internal_ip}:{port_tls}",
                "wordpress_config": wp_config_tls
            }
        
        if security_mode in ['dual-mode', 'plain-only'] and port_plain:
            handover_data["plaintext_connection"] = {
                "port": int(port_plain),
                "connection_string": f"redis://:{password}@{internal_ip}:{port_plain}",
                "wordpress_config": wp_config_plain
            }
        
        return {
            "success": True,
            "message": "Handover information retrieved",
            "data": handover_data
        }
    
    def regenerate_handover(self, name: str) -> Dict[str, Any]:
        """Regenerate handover package for a tenant"""
        success, stdout, stderr = executor.execute("handover", name)
        
        if success:
            return {
                "success": True,
                "message": f"Handover package regenerated for tenant {name}",
                "data": {"tenant": name}
            }
        else:
            return {
                "success": False,
                "message": "Failed to regenerate handover package",
                "error": "Handover regeneration failed"
            }
    
    def change_security_mode(self, name: str, security_mode: str) -> Dict[str, Any]:
        """Change security mode for a tenant"""
        if security_mode not in ['tls-only', 'dual-mode', 'plain-only']:
            return {
                "success": False,
                "message": "Invalid security mode",
                "error": "Security mode must be one of: tls-only, dual-mode, plain-only"
            }
        
        success, stdout, stderr = executor.execute("set-access", name, security_mode)
        
        if success:
            return {
                "success": True,
                "message": f"Security mode changed to {security_mode} for tenant {name}",
                "data": {"tenant": name, "security_mode": security_mode}
            }
        else:
            return {
                "success": False,
                "message": "Failed to change security mode",
                "error": stderr or stdout or "Mode change failed"
            }
    
    def enable_redisinsight(self, name: str) -> Dict[str, Any]:
        """Enable RedisInsight for a tenant"""
        success, stdout, stderr = executor.execute("insight-enable", name)
        
        if success:
            # The enable output is empty if it was already enabled
            result = self.get_redisinsight_status(name)
            if result["success"]:
                result["message"] = f"RedisInsight enabled for tenant {name}"
            return result
        else:
            return {
                "success": False,
                "message": "Failed to enable RedisInsight",
                "error": stderr or stdout or "Enable failed"
            }
    
    def disable_redisinsight(self, name: str) -> Dict[str, Any]:
        """Disable RedisInsight for a tenant"""
        success, stdout, stderr = executor.execute("insight-disable", name)
        
        if success:
            return {
                "success": True,
                "message": f"RedisInsight disabled for tenant {name}",
                "data": {"tenant": name}
            }
        else:
            return {
                "success": False,
                "message": "Failed to disable RedisInsight",
                "error": stderr or stdout or "Disable failed"
            }
    
    def get_redisinsight_status(self, name: str) -> Dict[str, Any]:
        """Get RedisInsight status for a tenant"""
        success, stdout, stderr = executor.execute("insight-status", name)
        
        if success:
            status_info = self._parse_redisinsight_status(stdout)
            return {
                "success": True,
                "message": "RedisInsight status retrieved",
                "data": {
                    "tenant": name,
                    "redisinsight": status_info
                }
            }
        else:
            return {
                "success": False,
                "message": "Failed to get RedisInsight status",
                "error": stderr or stdout or "Status retrieval failed"
            }
    
    def _parse_redisinsight_status(self, output: str) -> Dict[str, Any]:
        """Parse RedisInsight status output"""
        # Strip ANSI escape codes
        ansi_escape = re.compile(r'\x1B(?:[@-Z\\-_]|\[[0-?]*[ -/]*[@-~])')
        output = ansi_escape.sub('', output)
        
        result = {
            "enabled": False,
            "port": None,
            "public_url": None,
            "internal_url": None,
            "username": None,
            "password": None,
            "status": "stopped"
        }
        
        # Check if disabled
        if "DISABLED" in output.upper():
            return result
        
        result["enabled"] = True
        
        lines = output.split('\n')
        in_login_credentials = False
        
        for line in lines:
            line_stripped = line.strip()
            
            # Track which section we're in
            if 'Login Credentials:' in line_stripped:
                in_login_credentials = True
                continue
            elif 'Redis Connection' in line_stripped:
                in_login_credentials = False
                continue
            elif line_stripped and not line.startswith('  '):
                # New section started
                in_login_credentials = False
            
            # Parse values
            if 'Status:' in line_stripped:
                if 'RUNNING' in line_stripped.upper():
                    result["status"] = "running"
                elif 'STOPPED' in line_stripped.upper():
                    result["status"] = "stopped"
            elif 'Public:' in line_stripped:
                url = line_stripped.split(':', 1)[1].strip() if ':' in line_stripped else None
                result["public_url"] = url
                if url and ':' in url:
                    try:
                        result["port"] = int(url.split(':')[-1])
                    except:
                        pass
            elif 'Internal:' in line_stripped:
                result["internal_url"] = line_stripped.split(':', 1)[1].strip() if ':' in line_stripped else None
            elif 'Username:' in line_stripped and in_login_credentials:
                result["username"] = line_stripped.split(':', 1)[1].strip() if ':' in line_stripped else None
            elif 'Password:' in line_stripped and in_login_credentials:
                # Only take password from Login Credentials section, not Redis Connection section
                result["password"] = line_stripped.split(':', 1)[1].strip() if ':' in line_stripped else None
        
        return result
    
tenant_service = TenantService()
