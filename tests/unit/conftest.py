"""Lets the API import without an installed system."""
import os
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
os.environ.setdefault("REDIS_MGR_CLI", str(ROOT / "cli" / "cachepilot"))
