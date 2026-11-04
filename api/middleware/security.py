"""
CachePilot - Security Middleware

Security middleware for API including headers, rate limiting, request validation,
and content security policies.

Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
Company: MSRV Digital
Version: 2.1.2-Beta
License: MIT

Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
"""

from fastapi import Request, status
from fastapi.responses import JSONResponse
from starlette.middleware.base import BaseHTTPMiddleware
from typing import Callable, Dict, Any
import time
import logging
from datetime import datetime

logger = logging.getLogger(__name__)

class SecurityHeadersMiddleware(BaseHTTPMiddleware):
    async def dispatch(self, request: Request, call_next: Callable):
        response = await call_next(request)
        
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["X-Frame-Options"] = "SAMEORIGIN"  # Changed from DENY to allow same origin
        response.headers["X-XSS-Protection"] = "1; mode=block"
        response.headers["Strict-Transport-Security"] = "max-age=31536000; includeSubDomains"
        # Removed restrictive CSP - it was blocking frontend functionality
        # response.headers["Content-Security-Policy"] = "default-src 'self'"
        response.headers["Referrer-Policy"] = "strict-origin-when-cross-origin"
        response.headers["Permissions-Policy"] = "geolocation=(), microphone=(), camera=()"
        
        return response

def get_client_ip(request: Request) -> str:
    peer = request.client.host if request.client else "unknown"
    # Only nginx on this host may name the real client. X-Forwarded-For starts
    # with whatever the client sent, so it is never trusted. This needs uvicorn's
    # --no-proxy-headers, or request.client is already taken from that header.
    if peer in ("127.0.0.1", "::1"):
        return request.headers.get("X-Real-IP", peer)
    return peer

class RateLimitMiddleware(BaseHTTPMiddleware):
    def __init__(self, app, default_limit: int = 100, default_window: int = 60):
        super().__init__(app)
        self.limit = default_limit
        self.window = default_window
        self.requests: Dict[str, list] = {}
        self.next_prune = 0.0
    
    def _prune(self, now: float) -> None:
        if now < self.next_prune:
            return
        self.next_prune = now + self.window
        self.requests = {
            key: times for key, times in self.requests.items()
            if times and now - times[-1] < self.window
        }
    
    def _check_rate_limit(self, ip: str, path: str) -> bool:
        now = time.time()
        self._prune(now)
        
        request_key = f"{ip}:{path}"
        requests = [t for t in self.requests.get(request_key, []) if now - t < self.window]
        self.requests[request_key] = requests
        
        if len(requests) >= self.limit:
            return False
        
        requests.append(now)
        return True
    
    async def dispatch(self, request: Request, call_next: Callable):
        ip = get_client_ip(request)
        path = request.url.path
        
        if not self._check_rate_limit(ip, path):
            logger.warning(f"Rate limit exceeded for {ip} on {path}")
            return JSONResponse(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                content={
                    "detail": "Rate limit exceeded. Please try again later.",
                    "error": "too_many_requests"
                },
                headers={"Retry-After": "60"}
            )
        
        response = await call_next(request)
        return response

class RequestValidationMiddleware(BaseHTTPMiddleware):
    def __init__(self, app):
        super().__init__(app)
        self.suspicious_patterns = [
            r'\.\./\.\.',
            r'<script',
            r'javascript:',
            r'onclick=',
            r'onerror=',
            r'eval\(',
            r'exec\(',
            r'system\(',
            r'passthru\(',
            r'shell_exec\(',
            r'\${',
            r'`[^`]*`',
        ]
    
    def _contains_suspicious_pattern(self, value: str) -> bool:
        import re
        value_lower = value.lower()
        for pattern in self.suspicious_patterns:
            if re.search(pattern, value_lower):
                return True
        return False
    
    def _validate_query_params(self, request: Request) -> bool:
        for key, value in request.query_params.items():
            if self._contains_suspicious_pattern(str(value)):
                logger.warning(f"Suspicious query parameter detected: {key}={value}")
                return False
        return True
    
    async def dispatch(self, request: Request, call_next: Callable):
        if not self._validate_query_params(request):
            return JSONResponse(
                status_code=status.HTTP_400_BAD_REQUEST,
                content={
                    "detail": "Invalid request parameters",
                    "error": "bad_request"
                }
            )
        
        response = await call_next(request)
        return response

def sanitize_error_message(error: Exception, debug: bool = False) -> str:
    if debug:
        return str(error)
    
    error_type = type(error).__name__
    
    safe_errors = {
        "ValidationError": "Invalid input provided",
        "ValueError": "Invalid value",
        "KeyError": "Required field missing",
        "FileNotFoundError": "Resource not found",
        "PermissionError": "Access denied",
        "TimeoutError": "Request timeout",
    }
    
    return safe_errors.get(error_type, "An error occurred while processing your request")

def log_security_event(
    event_type: str,
    ip_address: str,
    details: Dict[str, Any],
    severity: str = "INFO"
):
    log_entry = {
        "timestamp": datetime.now().isoformat(),
        "event_type": event_type,
        "ip_address": ip_address,
        "severity": severity,
        **details
    }
    
    log_func = getattr(logger, severity.lower(), logger.info)
    log_func(f"Security event: {log_entry}")

class ContentSecurityMiddleware(BaseHTTPMiddleware):
    async def dispatch(self, request: Request, call_next: Callable):
        content_type = request.headers.get("content-type", "")
        
        if request.method in ["POST", "PUT", "PATCH"]:
            # Allow empty body with query params (e.g., security-mode change)
            # Only enforce Content-Type if there's actual content
            if content_type and "application/json" not in content_type:
                # Check if body is not empty
                body = await request.body()
                if body:  # Only reject if there's actual content with wrong type
                    return JSONResponse(
                        status_code=status.HTTP_415_UNSUPPORTED_MEDIA_TYPE,
                        content={
                            "detail": "Content-Type must be application/json",
                            "error": "unsupported_media_type"
                        }
                    )
        
        response = await call_next(request)
        return response
