"""
CachePilot - CLI Command Executor

Secure command execution wrapper for calling CachePilot CLI from API with
validation, sanitization, and comprehensive logging.

Author: Patrick Schlesinger <cachepilot@msrv-digital.de>
Company: MSRV Digital
Version: 2.1.2-Beta
License: MIT

Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
"""

import os
import re
import signal
import subprocess
import logging
import threading
from contextvars import ContextVar
from typing import Tuple, List
from api.config import settings
from api.utils.input_sanitization import sanitize_command_argument, ValidationError

logger = logging.getLogger(__name__)

# Below the 120s client timeout and 130s nginx timeout, above the CLI's own waits
# (up to 100s for the lock).
DEFAULT_TIMEOUT = 115

# Commands that can be stopped at any time. The others may be moving data, so they
# finish in the background after a timeout. Killing them would skip their rollback.
READ_ONLY_COMMANDS = {"health", "insight-status", "verify-backup"}

# Name of the API key of the current request, for the audit log of the CLI.
audit_user: ContextVar[str] = ContextVar("audit_user", default="api")

# The CLI colors its output, which must not reach the browser.
ANSI_CODES = re.compile(r'\x1b\[[0-9;]*m')

class CommandExecutor:
    ALLOWED_COMMANDS = {
        "new", "rm", "start", "stop", "restart",
        "set-mem", "set-access", "rotate", "handover",
        "backup", "restore", "verify-backup", "backup-enable", "backup-disable",
        "health", "insight-enable", "insight-disable", "insight-status"
    }
    
    def __init__(self, cli_path: str = None):
        self.cli_path = cli_path or settings.redis_mgr_cli
        self._validate_cli_path()
    
    def _validate_cli_path(self) -> None:
        if not os.path.exists(self.cli_path):
            logger.error(f"CLI path does not exist: {self.cli_path}")
            raise ValueError(f"CLI executable not found: {self.cli_path}")
        
        if not os.access(self.cli_path, os.X_OK):
            logger.error(f"CLI path is not executable: {self.cli_path}")
            raise ValueError(f"CLI executable not accessible: {self.cli_path}")
    
    def _validate_command(self, command: str) -> None:
        if not command or not isinstance(command, str):
            raise ValidationError("Command must be a non-empty string")
        
        if command not in self.ALLOWED_COMMANDS:
            logger.warning(f"Attempted to execute non-whitelisted command: {command}")
            raise ValidationError(f"Command '{command}' is not allowed")
    
    def _sanitize_arguments(self, args: tuple) -> List[str]:
        sanitized = []
        for arg in args:
            if not isinstance(arg, str):
                arg = str(arg)
            try:
                sanitized_arg = sanitize_command_argument(arg)
                sanitized.append(sanitized_arg)
            except ValidationError as e:
                logger.warning(f"Argument validation failed: {e}")
                raise
        return sanitized
    
    def _log_execution(self, command: str, args: tuple, success: bool, stderr: str = "") -> None:
        log_entry = {
            "command": command,
            "args": [str(arg) for arg in args],
            "success": success,
            "cli_path": self.cli_path
        }
        
        if success:
            logger.info(f"Command executed successfully: {log_entry}")
        else:
            logger.error(f"Command execution failed: {log_entry}, stderr: {stderr}")
    
    def execute(self, command: str, *args, timeout: int = DEFAULT_TIMEOUT) -> Tuple[bool, str, str]:
        try:
            self._validate_command(command)
            sanitized_args = self._sanitize_arguments(args)
        except ValidationError as e:
            error_msg = str(e)
            logger.warning(f"Command validation failed: {error_msg}")
            return False, "", error_msg
        
        cmd = [self.cli_path, command] + sanitized_args
        
        try:
            process = subprocess.Popen(
                cmd,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                cwd=settings.redis_mgr_path,
                env={**os.environ, "AUDIT_USER": audit_user.get()},
                start_new_session=True
            )
            stdout, stderr = process.communicate(timeout=timeout)
            
            success = process.returncode == 0
            self._log_execution(command, args, success, stderr)
            
            return (
                success,
                ANSI_CODES.sub('', stdout),
                ANSI_CODES.sub('', stderr)
            )
        except subprocess.TimeoutExpired:
            if command in READ_ONLY_COMMANDS:
                os.killpg(process.pid, signal.SIGKILL)
                error_msg = f"Command timeout after {timeout}s"
            else:
                error_msg = (f"Still running after {timeout}s. It continues in the background, "
                             "check the tenant in a few minutes before you try again.")
            # Keep reading, or the command blocks on a full pipe
            threading.Thread(target=process.communicate, daemon=True).start()
            self._log_execution(command, args, False, error_msg)
            return False, "", error_msg
        except Exception as e:
            error_msg = "Command execution error"
            logger.error(f"Unexpected error executing command: {e}")
            self._log_execution(command, args, False, error_msg)
            return False, "", error_msg

executor = CommandExecutor()
