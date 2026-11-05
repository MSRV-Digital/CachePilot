"""Helpers for the end-to-end suite. Runs only inside the sandbox."""
import os
import pathlib
import subprocess
import time
import uuid

import httpx
import pytest

BASE = "http://127.0.0.1"
KEY = os.environ["E2E_API_KEY"]
TENANTS = pathlib.Path("/var/cachepilot/tenants")
BACKUPS = pathlib.Path("/var/cachepilot/backups")
HOST = "10.99.0.1"
CA = "/var/cachepilot/ca/ca.crt"


def pytest_addoption(parser):
    parser.addoption("--repeat", type=int, default=1, help="run each test this many times")


def pytest_generate_tests(metafunc):
    repeat = metafunc.config.getoption("repeat")
    if repeat > 1:
        metafunc.fixturenames.append("run_number")
        metafunc.parametrize("run_number", range(1, repeat + 1))


def sh(*cmd, check=True, timeout=240, env=None):
    result = subprocess.run(
        cmd, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL,
        env={**os.environ, **(env or {})},
    )
    if check and result.returncode != 0:
        raise AssertionError(f"{cmd[:3]} failed: {result.stdout}\n{result.stderr}")
    return result


def cli(*args, check=True, timeout=240):
    return sh("cachepilot", *args, check=check, timeout=timeout)


def api(method, path, **kwargs):
    headers = kwargs.pop("headers", {"X-API-Key": KEY})
    return httpx.request(method, f"{BASE}/api/v1{path}", headers=headers, timeout=170, **kwargs)


def config(name):
    values = {}
    for line in (TENANTS / name / "config.env").read_text().splitlines():
        if "=" in line:
            key, value = line.split("=", 1)
            values[key] = value
    return values


def rcli(name, *cmd, check=True):
    """Runs redis-cli inside the tenant container, using the tenant's mode."""
    cfg = config(name)
    args = ["-p", "6379"]
    if cfg["SECURITY_MODE"] != "plain-only":
        args = ["-p", "6380", "--tls", "--cacert", "/certs/ca.crt",
                "--cert", "/certs/redis.crt", "--key", "/certs/redis.key"]
    return sh("docker", "exec", "-e", f"REDISCLI_AUTH={cfg['PASSWORD']}",
              f"redis-{name}", "redis-cli", *args, *cmd, check=check).stdout.strip()


def external(name, port, tls, *cmd, password=None):
    """Connects from outside the container, like a customer would."""
    args = ["redis-cli", "-h", HOST, "-p", str(port)]
    if tls:
        args += ["--tls", "--cacert", CA]
    auth = password if password is not None else config(name)["PASSWORD"]
    return sh(*args, *cmd, check=False, timeout=8, env={"REDISCLI_AUTH": auth})


def assert_pong(name, port, tls, password=None):
    result = external(name, port, tls, "PING", password=password)
    assert "PONG" in result.stdout, f"{name}:{port} tls={tls}: {result.stdout} {result.stderr}"


def assert_ports_match_mode(name):
    cfg = config(name)
    if cfg["SECURITY_MODE"] in ("tls-only", "dual-mode"):
        assert_pong(name, cfg["PORT_TLS"], True)
    if cfg["SECURITY_MODE"] in ("dual-mode", "plain-only"):
        assert_pong(name, cfg["PORT_PLAIN"], False)


def health(name):
    return sh("docker", "inspect", "-f", "{{.State.Health.Status}}", f"redis-{name}",
              check=False).stdout.strip()


def wait_healthy(name, seconds=45):
    deadline = time.time() + seconds
    while time.time() < deadline:
        if health(name) == "healthy":
            return
        time.sleep(1)
    raise AssertionError(f"{name} is {health(name)!r} after {seconds}s")


def fill(name, count=500):
    script = "for i=1,ARGV[1] do redis.call('SET','k'..i,'v'..i) end return 1"
    rcli(name, "EVAL", script, "0", str(count))


def stored(name):
    """Returns how many k<i>=v<i> pairs are present and correct."""
    script = ("local n=0 for i=1,ARGV[1] do "
              "if redis.call('GET','k'..i)=='v'..i then n=n+1 end end return n")
    return int(rcli(name, "EVAL", script, "0", "2000").split()[-1])


@pytest.fixture
def tenant():
    """Creates tenants through the API and removes them afterwards."""
    created = []

    def make(mode="tls-only", persistence="memory-only"):
        name = "e" + uuid.uuid4().hex[:10]
        response = api("POST", "/tenants", json={
            "tenant_name": name, "maxmemory_mb": 64, "docker_limit_mb": 128,
            "security_mode": mode, "persistence_mode": persistence})
        assert response.status_code == 200, response.text
        created.append(name)
        wait_healthy(name)
        return name

    yield make
    for name in created:
        cli("rm", name, "--force", check=False)


@pytest.fixture
def compose_wrapper():
    """Replaces docker-compose with a script, to inject failures or delays."""
    real = pathlib.Path("/usr/bin/docker-compose")
    saved = pathlib.Path("/usr/bin/docker-compose.real")
    original = real.read_bytes()
    saved.write_bytes(original)
    saved.chmod(0o755)

    def install(script):
        real.unlink()
        real.write_text("#!/bin/bash\n" + script + "\n")
        real.chmod(0o755)

    yield install
    real.unlink()
    real.write_bytes(original)
    real.chmod(0o755)
    saved.unlink()

