"""
CachePilot - Backup Service

Business logic for backup creation, restoration, verification, and management.

Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
Company: MSRV Digital
Version: 2.1.2-Beta
License: MIT

Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
"""

from typing import Dict, Any
from api.utils.executor import executor
from api.utils.input_sanitization import validate_backup_name, ValidationError
from api.config import settings
from pathlib import Path

class BackupService:
    def __init__(self):
        """Initialize backup service with configuration"""
        self.settings = settings
    
    def create_backup(self, tenant: str) -> Dict[str, Any]:
        success, stdout, stderr = executor.execute("backup", tenant)
        
        if success:
            return {
                "success": True,
                "message": f"Backup created for tenant {tenant}",
                "data": {"tenant": tenant}
            }
        return {
            "success": False,
            "message": "Failed to create backup",
            "error": stderr or stdout or "Backup creation failed"
        }
    
    def list_backups(self, tenant: str) -> Dict[str, Any]:
        """List backups by directly accessing backup directory"""
        import os
        import glob
        
        backup_dir = self.settings.backups_dir
        pattern = os.path.join(backup_dir, f"{tenant}_*.tar.gz")
        
        try:
            backup_files = glob.glob(pattern)
            backups = []
            
            for backup_path in sorted(backup_files, reverse=True):
                filename = os.path.basename(backup_path)
                size_bytes = os.path.getsize(backup_path)
                # Convert bytes to human readable format
                if size_bytes < 1024:
                    size = f"{size_bytes}B"
                elif size_bytes < 1024 * 1024:
                    size = f"{size_bytes / 1024:.1f}KB"
                elif size_bytes < 1024 * 1024 * 1024:
                    size = f"{size_bytes / (1024 * 1024):.1f}MB"
                else:
                    size = f"{size_bytes / (1024 * 1024 * 1024):.1f}GB"
                
                backups.append({
                    "file": filename,
                    "size": size
                })
            
            return {
                "success": True,
                "message": f"Found {len(backups)} backups",
                "data": {"tenant": tenant, "backups": backups}
            }
        except Exception as e:
            return {
                "success": False,
                "message": "Failed to list backups",
                "error": str(e)
            }
    
    def restore_backup(self, tenant: str, backup_file: str) -> Dict[str, Any]:
        """Restore a tenant from one of its own backups"""
        try:
            validate_backup_name(backup_file)
        except ValidationError as e:
            return {
                "success": False,
                "message": "Invalid backup file",
                "error": str(e)
            }
        
        if not backup_file.startswith(f"{tenant}_"):
            return {
                "success": False,
                "message": "Invalid backup file",
                "error": "Backup file does not belong to this tenant"
            }
        
        success, stdout, stderr = executor.execute("restore", tenant, backup_file, "--yes")
        
        if success:
            return {
                "success": True,
                "message": f"Tenant {tenant} restored from backup successfully",
                "data": {"tenant": tenant, "backup_file": backup_file}
            }
        return {
            "success": False,
            "message": "Failed to restore backup",
            "error": stderr or stdout or "Restore failed"
        }
    
    def verify_backup(self, backup_file: str) -> Dict[str, Any]:
        try:
            validate_backup_name(backup_file)
        except ValidationError as e:
            return {
                "success": False,
                "message": "Invalid backup file",
                "error": str(e)
            }
        
        success, stdout, stderr = executor.execute("verify-backup", backup_file)
        
        if success:
            return {
                "success": True,
                "message": "Backup verification successful",
                "data": {"backup_file": backup_file, "valid": True}
            }
        else:
            return {
                "success": False,
                "message": "Backup verification failed",
                "error": stderr or stdout
            }
    
    def enable_auto_backup(self, tenant: str) -> Dict[str, Any]:
        success, stdout, stderr = executor.execute("backup-enable", tenant)
        
        if success:
            return {
                "success": True,
                "message": f"Automated backups enabled for {tenant}",
                "data": {"tenant": tenant, "auto_backup": True}
            }
        else:
            return {
                "success": False,
                "message": "Failed to enable automated backups",
                "error": stderr or stdout
            }
    
    def disable_auto_backup(self, tenant: str) -> Dict[str, Any]:
        success, stdout, stderr = executor.execute("backup-disable", tenant)
        
        if success:
            return {
                "success": True,
                "message": f"Automated backups disabled for {tenant}",
                "data": {"tenant": tenant, "auto_backup": False}
            }
        else:
            return {
                "success": False,
                "message": "Failed to disable automated backups",
                "error": stderr or stdout
            }
    
    def delete_backup(self, tenant: str, backup_file: str) -> Dict[str, Any]:
        """Delete a specific backup file"""
        import os
        
        # Use configured backup directory
        backup_dir = self.settings.backups_dir
        backup_path = Path(backup_dir) / backup_file
        
        # Security check: ensure the backup file belongs to the tenant
        try:
            validate_backup_name(backup_file)
        except ValidationError as e:
            return {
                "success": False,
                "message": "Invalid backup file",
                "error": str(e)
            }
        
        if not backup_file.startswith(f"{tenant}_"):
            return {
                "success": False,
                "message": "Invalid backup file",
                "error": "Backup file does not belong to this tenant"
            }
        
        if not backup_path.exists():
            return {
                "success": False,
                "message": "Backup file not found",
                "error": f"Backup file {backup_file} does not exist"
            }
        
        try:
            os.remove(backup_path)
            return {
                "success": True,
                "message": f"Backup {backup_file} deleted successfully",
                "data": {"tenant": tenant, "backup_file": backup_file}
            }
        except Exception as e:
            return {
                "success": False,
                "message": "Failed to delete backup",
                "error": str(e)
            }

backup_service = BackupService()
