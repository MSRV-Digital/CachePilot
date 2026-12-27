"""
CachePilot - Monitoring Service

Business logic for health checks, metrics collection, alerts, and statistics.

Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
Company: MSRV Digital
Version: 2.1.2-Beta
License: MIT

Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
"""

from typing import Dict, Any, Optional
from api.utils.executor import executor
from api.config import settings
from pathlib import Path
import fcntl
import json
import os
import threading
import time
from datetime import datetime, timezone
from functools import wraps

STATUS_CACHE_SECONDS = 8
CGROUP_ROOT = Path("/sys/fs/cgroup")

def cgroup_memory(container_id: str) -> Optional[int]:
    """Memory without reclaimable file cache, the number `docker stats` shows, but
    without its 2 second wait. None if this host does not use cgroup v2."""
    for path in (f"system.slice/docker-{container_id}.scope", f"docker/{container_id}"):
        try:
            usage = int((CGROUP_ROOT / path / "memory.current").read_text())
            details = dict(line.split() for line in (CGROUP_ROOT / path / "memory.stat").read_text().splitlines())
            return max(usage - int(details["inactive_file"]), 0)
        except OSError:
            continue
    return None

def cached(seconds: float):
    """Shares one result between callers, so open browser tabs cannot stack up
    slow Docker calls. Waiting callers get the result of the call in progress."""
    def decorate(function):
        lock = threading.Lock()
        value = None
        valid_until = 0.0
        
        @wraps(function)
        def wrapper(self):
            nonlocal value, valid_until
            with lock:
                if time.monotonic() >= valid_until:
                    value = function(self)
                    valid_until = time.monotonic() + (seconds if value.get("success") else 0)
                return value
        
        return wrapper
    return decorate

class MonitoringService:
    def __init__(self):
        """Initialize monitoring service with configuration"""
        self.settings = settings
    
    @cached(STATUS_CACHE_SECONDS)
    def get_health_status(self) -> Dict[str, Any]:
        success, stdout, stderr = executor.execute("health", "--json")
        
        if success:
            try:
                health_data = json.loads(stdout)
                return {
                    "success": True,
                    "message": "Health check completed",
                    "data": health_data
                }
            except json.JSONDecodeError as e:
                return {
                    "success": False,
                    "message": "Failed to parse health data",
                    "error": f"JSON decode error: {str(e)}"
                }
        else:
            return {
                "success": False,
                "message": "Health check failed",
                "error": stderr or stdout
            }
    
    @cached(STATUS_CACHE_SECONDS)
    def get_global_stats(self) -> Dict[str, Any]:
        # Direct Python implementation - much faster than bash subprocess
        import subprocess
        import re
        
        try:
            # Count tenants from directory
            tenants_dir = Path(self.settings.tenants_dir)
            total_tenants = len([d for d in tenants_dir.iterdir() if d.is_dir()])
            
            # Get running containers (FAST)
            result = subprocess.run(
                ["docker", "ps", "--no-trunc", "--filter", "name=redis-", "--format", "{{.Names}} {{.ID}}"],
                capture_output=True,
                text=True,
                timeout=5,
                check=False
            )
            running_containers = [line for line in result.stdout.strip().split('\n') if line.startswith('redis-')]
            running_tenants = len(running_containers)
            
            memory = [cgroup_memory(line.split()[1]) for line in running_containers]
            total_memory = sum(value or 0 for value in memory)
            if None in memory:
                total_memory = 0
                result = subprocess.run(
                    ["docker", "stats", "--no-stream", "--format", "{{.Name}}\t{{.MemUsage}}"],
                    capture_output=True,
                    text=True,
                    timeout=15,
                    check=False
                )
                
                for line in result.stdout.strip().split('\n'):
                    if line.startswith('redis-'):
                        parts = line.split('\t')
                        if len(parts) >= 2:
                            mem_str = parts[1].split('/')[0].strip()
                            # Parse memory (e.g., "123.4MiB" or "1.2GiB")
                            if match := re.match(r'([0-9.]+)(KiB|MiB|GiB)', mem_str):
                                value, unit = match.groups()
                                total_memory += int(float(value) * {'KiB': 1024, 'MiB': 1024 ** 2, 'GiB': 1024 ** 3}[unit])
            
            formatted_stats = {
                "total_tenants": total_tenants,
                "running_tenants": running_tenants,
                "running": running_tenants,
                "stopped_tenants": total_tenants - running_tenants,
                "stopped": total_tenants - running_tenants,
                "total_memory_used": total_memory
            }
            
            return {
                "success": True,
                "message": "Statistics retrieved",
                "data": formatted_stats
            }
            
        except Exception as e:
            return {
                "success": False,
                "message": "Failed to retrieve statistics",
                "error": str(e)
            }
    
    def get_alerts(self, severity: str = None, tenant: str = None, resolved: bool = None) -> Dict[str, Any]:
        # Use configured logs directory
        alert_file = Path(self.settings.logs_dir) / "alerts" / "history.json"
        
        if not alert_file.exists():
            return {
                "success": True,
                "message": "No alerts found",
                "data": {"alerts": []}
            }
        
        try:
            with open(alert_file, 'r') as f:
                all_alerts = json.load(f)
            
            filtered = all_alerts
            
            if severity:
                filtered = [a for a in filtered if a.get('severity') == severity]
            
            if tenant:
                filtered = [a for a in filtered if a.get('tenant') == tenant]
            
            if resolved is not None:
                filtered = [a for a in filtered if a.get('resolved') == resolved]
            
            return {
                "success": True,
                "message": f"Found {len(filtered)} alerts",
                "data": {"alerts": filtered}
            }
        except Exception as e:
            return {
                "success": False,
                "message": "Failed to retrieve alerts",
                "error": str(e)
            }
    
    def resolve_alert(self, alert_id: str) -> Dict[str, Any]:
        # Use configured logs directory
        alert_file = Path(self.settings.logs_dir) / "alerts" / "history.json"
        
        if not alert_file.exists():
            return {
                "success": False,
                "message": "Alert not found",
                "error": "No alerts file exists"
            }
        
        try:
            # Same lock as alerts.sh, so parallel writers cannot lose an update.
            with open(f"{alert_file}.lock", 'w') as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                
                with open(alert_file, 'r') as f:
                    alerts = json.load(f)
                
                found = False
                for alert in alerts:
                    if alert.get('id') == alert_id:
                        alert['resolved'] = True
                        alert['resolved_at'] = datetime.now(timezone.utc).isoformat()
                        found = True
                        break
                
                if found:
                    temp_file = f"{alert_file}.tmp"
                    with open(temp_file, 'w') as f:
                        json.dump(alerts, f, indent=2)
                    os.replace(temp_file, alert_file)
            
            if found:
                return {
                    "success": True,
                    "message": f"Alert {alert_id} resolved",
                    "data": {"alert_id": alert_id}
                }
            else:
                return {
                    "success": False,
                    "message": "Alert not found",
                    "error": f"No alert with ID {alert_id}"
                }
        except Exception as e:
            return {
                "success": False,
                "message": "Failed to resolve alert",
                "error": str(e)
            }
    
    def get_tenant_metrics(self, tenant: str, hours: int = 24) -> Dict[str, Any]:
        metrics_dir = Path(self.settings.logs_dir) / "metrics"
        cutoff_time = datetime.now(timezone.utc).timestamp() - (hours * 3600)
        
        try:
            filtered = []
            for metrics_file in sorted(metrics_dir.glob(f"{tenant}_*.jsonl")):
                with open(metrics_file, 'r') as f:
                    for line in f:
                        try:
                            metric = json.loads(line)
                            timestamp = datetime.fromisoformat(metric['timestamp'].replace('Z', '+00:00'))
                        except (ValueError, KeyError):
                            continue  # a half-written line must not hide the rest
                        if timestamp.timestamp() > cutoff_time:
                            filtered.append(metric)
            
            return {
                "success": True,
                "message": f"Retrieved {len(filtered)} metrics",
                "data": {"metrics": filtered}
            }
        except Exception as e:
            return {
                "success": False,
                "message": "Failed to retrieve metrics",
                "error": str(e)
            }

monitoring_service = MonitoringService()
