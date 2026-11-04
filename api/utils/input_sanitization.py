"""
CachePilot - Input Sanitization Utilities

Comprehensive validation and sanitization for all user inputs to prevent
injection attacks, directory traversal, and security vulnerabilities.

Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
Company: MSRV Digital
Version: 2.1.2-Beta
License: MIT

Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
"""

import re

class ValidationError(Exception):
    """Raised when input validation fails."""
    pass

def sanitize_tenant_name(name: str) -> str:
    if not name or not isinstance(name, str):
        raise ValidationError("Tenant name must be a non-empty string")
    
    if len(name) < 3 or len(name) > 63:
        raise ValidationError("Tenant name must be 3-63 characters long")
    
    if not re.match(r'^[a-z][a-z0-9-]*[a-z0-9]$', name):
        raise ValidationError(
            "Tenant name must start with a letter, contain only lowercase "
            "letters, numbers, and hyphens, and not end with a hyphen"
        )
    
    if '--' in name:
        raise ValidationError("Tenant name cannot contain consecutive hyphens")
    
    reserved_names = {'test', 'prod', 'dev', 'staging', 'localhost', 'redis', 'admin', 'root', 'system'}
    if name in reserved_names:
        raise ValidationError(f"Tenant name '{name}' is reserved")
    
    return name

def sanitize_command_argument(arg: str) -> str:
    if not isinstance(arg, str):
        raise ValidationError("Argument must be a string")
    
    dangerous_chars = [';', '|', '&', '$', '`', '\n', '\r', '>', '<', '(', ')', '{', '}']
    for char in dangerous_chars:
        if char in arg:
            raise ValidationError(f"Argument contains dangerous character: {char}")
    
    if '..' in arg:
        raise ValidationError("Argument contains directory traversal pattern")
    
    return arg.strip()

def validate_backup_name(name: str) -> bool:
    if not name or not isinstance(name, str):
        raise ValidationError("Backup name must be a non-empty string")
    
    name = name.strip()
    
    if not re.match(r'^[a-zA-Z0-9_-]+\.(?:tar\.gz|zip)$', name):
        raise ValidationError("Invalid backup file name format")
    
    if len(name) > 255:
        raise ValidationError("Backup name too long")
    
    return True
