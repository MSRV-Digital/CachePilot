"""
CachePilot - API Data Models

Pydantic models for request/response validation, type safety, and API documentation.

Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
Company: MSRV Digital
Version: 2.1.2-Beta
License: MIT

Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
"""

from fastapi import Path
from pydantic import BaseModel, ConfigDict, Field, field_validator
from typing import Annotated, Optional, Dict, Any
from enum import Enum
from api.utils.input_sanitization import sanitize_tenant_name, ValidationError

# Wider than the rule for new tenants, so tenants created under older rules stay
# manageable. Still safe to use in paths and shell arguments.
TENANT_NAME_PATTERN = r'^[a-z0-9][a-z0-9-]{0,62}$'
TenantName = Annotated[str, Path(pattern=TENANT_NAME_PATTERN)]

class SecurityMode(str, Enum):
    TLS_ONLY = "tls-only"
    DUAL_MODE = "dual-mode"
    PLAIN_ONLY = "plain-only"

class PersistenceMode(str, Enum):
    MEMORY_ONLY = "memory-only"
    PERSISTENT = "persistent"

def check_docker_limit(docker_limit_mb: int, maxmemory_mb: Optional[int]) -> int:
    if maxmemory_mb is not None and docker_limit_mb < maxmemory_mb * 1.5:
        raise ValueError('docker_limit_mb must be at least 1.5x maxmemory_mb')
    return docker_limit_mb

class TenantCreateRequest(BaseModel):
    model_config = ConfigDict(extra='forbid')
    
    tenant_name: str
    maxmemory_mb: int = Field(default=256, ge=64, le=4096)
    docker_limit_mb: int = Field(default=512, ge=128, le=8192)
    security_mode: SecurityMode = Field(default=SecurityMode.TLS_ONLY)
    persistence_mode: PersistenceMode = Field(default=PersistenceMode.MEMORY_ONLY)
    
    @field_validator('tenant_name')
    @classmethod
    def validate_tenant_name(cls, v):
        try:
            return sanitize_tenant_name(v)
        except ValidationError as e:
            raise ValueError(str(e))
    
    @field_validator('docker_limit_mb')
    @classmethod
    def validate_docker_limit(cls, v, info):
        return check_docker_limit(v, info.data.get('maxmemory_mb'))

class TenantUpdateRequest(BaseModel):
    maxmemory_mb: int = Field(ge=64, le=4096)
    docker_limit_mb: int = Field(ge=128, le=8192)
    
    @field_validator('docker_limit_mb')
    @classmethod
    def validate_docker_limit(cls, v, info):
        return check_docker_limit(v, info.data.get('maxmemory_mb'))

class ApiResponse(BaseModel):
    success: bool
    message: str
    data: Optional[Dict[str, Any]] = None
    error: Optional[str] = None

class BackupRequest(BaseModel):
    tenant: str = Field(pattern=TENANT_NAME_PATTERN)

class RestoreRequest(BaseModel):
    tenant: str = Field(pattern=TENANT_NAME_PATTERN)
    backup_file: str
