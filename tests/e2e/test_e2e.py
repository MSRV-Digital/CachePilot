"""End-to-end tests against the real CLI, API, nginx, cron and Docker.

Every test maps to an audit finding. Nothing here touches the host.
"""
import concurrent.futures
import json
import pathlib
import ssl
import socket
import subprocess
import tarfile
import threading
import time

import httpx
import pytest

from conftest import (BACKUPS, BASE, CA, HOST, KEY, TENANTS, api, assert_pong,
                      assert_ports_match_mode, cli, compose_wrapper, config,
                      external, fill, health, rcli, sh, stored,
                      tenant, wait_healthy)

MODES = ["tls-only", "dual-mode", "plain-only"]
PERSISTENCE = ["memory-only", "persistent"]


def memory_limit(name):
    return int(sh("docker", "inspect", "-f", "{{.HostConfig.Memory}}", f"redis-{name}").stdout)


def compose_up_env(name, container):
    return sh("docker", "inspect", "-f", "{{json .Config.Env}}", f"{container}-{name}").stdout


def latest_backup(name):
    return sorted(BACKUPS.glob(f"{name}_*.tar.gz"))[-1].name


# --- Lifecycle ---------------------------------------------------------------

@pytest.mark.parametrize("mode", MODES)
@pytest.mark.parametrize("persistence", PERSISTENCE)
def test_lifecycle(tenant, mode, persistence):
    name = tenant(mode, persistence)
    assert_ports_match_mode(name)
    assert api("GET", f"/tenants/{name}").json()["data"]["status"] == "running"
    assert name in [t["tenant"] for t in api("GET", "/tenants").json()["data"]["tenants"]]

    fill(name)
    assert api("POST", f"/tenants/{name}/restart").status_code == 200
    wait_healthy(name)
    assert stored(name) == 500

    assert api("POST", f"/tenants/{name}/stop").status_code == 200
    assert api("POST", f"/tenants/{name}/start").status_code == 200
    wait_healthy(name)
    assert stored(name) == (500 if persistence == "persistent" else 0)

    assert api("DELETE", f"/tenants/{name}", params={"force": True}).status_code == 200
    assert not (TENANTS / name).exists()


def next_free_tls_port():
    used = {int(config(d.name)["PORT_TLS"] or 0) for d in TENANTS.iterdir()}
    return next(p for p in range(7300, 7600) if p not in used)


def test_failed_create_can_be_retried():
    port = next_free_tls_port()
    blocker = socket.socket()
    blocker.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    blocker.bind((HOST, port))
    blocker.listen()
    name = "efailedcreate"
    body = {"tenant_name": name, "maxmemory_mb": 64, "docker_limit_mb": 128}
    try:
        assert api("POST", "/tenants", json=body).status_code == 400
        assert not (TENANTS / name).exists()
    finally:
        blocker.close()
    try:
        assert api("POST", "/tenants", json=body).status_code == 200
        wait_healthy(name)
    finally:
        cli("rm", name, "--force", check=False)


def test_create_on_existing_tenant_changes_nothing(tenant):
    name = tenant("plain-only")
    fill(name)
    before = config(name)
    body = {"tenant_name": name, "maxmemory_mb": 64, "docker_limit_mb": 128}
    assert api("POST", "/tenants", json=body).status_code == 400
    assert config(name) == before
    assert stored(name) == 500


def test_custom_password_is_rejected():
    body = {"tenant_name": "epassword", "maxmemory_mb": 64, "docker_limit_mb": 128,
            "password": "chosen-by-client"}
    assert api("POST", "/tenants", json=body).status_code == 422
    assert not (TENANTS / "epassword").exists()


@pytest.mark.parametrize("bad", ["ab", "1abc", "abc-", "a--b"])
def test_new_tenant_name_rules_match_everywhere(bad):
    body = {"tenant_name": bad, "maxmemory_mb": 64, "docker_limit_mb": 128}
    assert api("POST", "/tenants", json=body).status_code == 422
    assert cli("new", bad, check=False).returncode != 0
    assert not (TENANTS / bad).exists()


def test_existing_tenant_with_old_style_name_still_works(tenant):
    """A name the new rule refuses must stay manageable once it exists."""
    name = tenant("plain-only")
    old_style = "9oldname"
    cli("stop", name)
    (TENANTS / name).rename(TENANTS / old_style)
    text = (TENANTS / old_style / "docker-compose.yml").read_text().replace(name, old_style)
    (TENANTS / old_style / "docker-compose.yml").write_text(text)
    try:
        assert cli("start", old_style, check=False).returncode == 0
        assert api("GET", f"/tenants/{old_style}").status_code == 200
    finally:
        cli("rm", old_style, "--force", check=False)
        cli("new", name, "64", "128", "plain-only", check=False)


# --- Findings 4, 7: RedisInsight and health --------------------------------

@pytest.mark.parametrize("mode", MODES)
def test_redisinsight_keeps_tenant_reachable(tenant, mode):
    name = tenant(mode)
    assert api("POST", f"/tenants/{name}/redisinsight/enable").status_code == 200
    wait_healthy(name)
    assert_ports_match_mode(name)
    assert "redisinsight" in sh("docker", "ps", "--format", "{{.Names}}").stdout

    assert api("DELETE", f"/tenants/{name}/redisinsight").status_code == 200
    wait_healthy(name)
    assert_ports_match_mode(name)
    compose = (TENANTS / name / "docker-compose.yml").read_text()
    assert "redisinsight" not in compose
    cli("restart", name)
    wait_healthy(name)
    assert_ports_match_mode(name)


def test_start_fails_for_unhealthy_container(tenant, compose_wrapper):
    name = tenant("plain-only")
    cli("stop", name)
    path = TENANTS / name / "docker-compose.yml"
    good = path.read_text()
    path.write_text(good.replace('"PING"', '"NOSUCHCOMMAND"').replace(
        '"CMD", "redis-cli"', '"CMD", "false", "redis-cli"'))
    result = sh("bash", "-c", f"""
        source /opt/cachepilot/cli/lib/common.sh; source /opt/cachepilot/cli/lib/docker.sh
        set +e; start_container {name}; echo rc=$?""", check=False,
                env={"LIB_DIR": "/opt/cachepilot/cli/lib"}, timeout=150)
    path.write_text(good)
    assert "rc=1" in result.stdout


# --- Findings 5, 6: mode, memory, password -----------------------------------

@pytest.mark.parametrize("source,target", [
    (a, b) for a in MODES for b in MODES if a != b])
def test_mode_change_keeps_data_and_moves_ports(tenant, source, target):
    name = tenant(source, "persistent")
    fill(name)
    response = api("POST", f"/tenants/{name}/security-mode", params={"security_mode": target})
    assert response.status_code == 200, response.text
    wait_healthy(name)
    assert_ports_match_mode(name)
    conf = (TENANTS / name / "redis.conf").read_text()
    assert "appendonly yes" in conf, "persistence was switched off"
    assert stored(name) == 500
    cli("restart", name)
    wait_healthy(name)
    assert stored(name) == 500


def test_mode_change_keeps_memory_only_data(tenant):
    name = tenant("tls-only", "memory-only")
    fill(name)
    api("POST", f"/tenants/{name}/security-mode", params={"security_mode": "dual-mode"})
    wait_healthy(name)
    assert stored(name) == 500
    assert not (TENANTS / name / "data" / "dump.rdb").exists()


def test_memory_change_reaches_container(tenant):
    name = tenant("plain-only")
    fill(name)
    response = api("PATCH", f"/tenants/{name}", json={"maxmemory_mb": 96, "docker_limit_mb": 256})
    assert response.status_code == 200, response.text
    wait_healthy(name)
    assert memory_limit(name) == 256 * 1024 * 1024
    assert "maxmemory:100663296" in rcli(name, "INFO", "memory")
    assert stored(name) == 500


def test_memory_change_needs_both_limits(tenant):
    name = tenant("plain-only")
    assert api("PATCH", f"/tenants/{name}", json={"maxmemory_mb": 96}).status_code == 422


@pytest.mark.parametrize("insight", [False, True])
def test_password_rotation(tenant, insight):
    name = tenant("dual-mode")
    fill(name)
    if insight:
        api("POST", f"/tenants/{name}/redisinsight/enable")
        wait_healthy(name)
    old = config(name)["PASSWORD"]
    response = api("POST", f"/tenants/{name}/rotate-password")
    assert response.status_code == 200, response.text
    new = response.json()["data"]["new_password"]
    assert new == config(name)["PASSWORD"] and new != old
    wait_healthy(name)
    assert_pong(name, config(name)["PORT_TLS"], True, password=new)
    assert "PONG" not in external(name, config(name)["PORT_TLS"], True, "PING", password=old).stdout
    assert stored(name) == 500
    if insight:
        assert new in compose_up_env(name, "redisinsight")


# --- Findings 2, 3, 15: backup and restore -----------------------------------

@pytest.mark.parametrize("persistence", PERSISTENCE)
@pytest.mark.parametrize("mode", ["tls-only", "plain-only"])
def test_backup_and_restore_bring_back_every_key(tenant, mode, persistence):
    name = tenant(mode, persistence)
    fill(name)
    assert api("POST", "/system/backup", json={"tenant": name}).status_code == 200
    backup = latest_backup(name)
    with tarfile.open(BACKUPS / backup) as archive:
        assert "./data/dump.rdb" in archive.getnames(), "backup has no Redis data"
    assert "cmdstat_save:" not in rcli(name, "INFO", "commandstats"), "backup blocked the tenant"
    if persistence == "memory-only":
        assert not (TENANTS / name / "data" / "dump.rdb").exists()

    rcli(name, "FLUSHALL")
    assert stored(name) == 0
    response = api("POST", "/system/restore", json={"tenant": name, "backup_file": backup})
    assert response.status_code == 200, response.text
    wait_healthy(name)
    assert stored(name) == 500
    assert_ports_match_mode(name)
    if persistence == "memory-only":
        assert not (TENANTS / name / "data" / "dump.rdb").exists()
    assert not list(TENANTS.parent.glob(f".restore*{name}*"))


def test_broken_archive_leaves_tenant_untouched(tenant):
    name = tenant("plain-only")
    fill(name)
    broken = BACKUPS / f"{name}_20200101_000000.tar.gz"
    broken.write_bytes(b"not a tar file")
    response = api("POST", "/system/restore", json={"tenant": name, "backup_file": broken.name})
    assert response.status_code == 400
    assert stored(name) == 500
    assert health(name) == "healthy"


def test_failed_restart_during_restore_rolls_back(tenant, compose_wrapper):
    name = tenant("plain-only")
    fill(name, 100)
    assert api("POST", "/system/backup", json={"tenant": name}).status_code == 200
    backup = latest_backup(name)
    fill(name, 500)
    password = config(name)["PASSWORD"]
    # "down" works, the first "up" fails, later calls behave normally.
    marker = "/tmp/compose-failed-once"
    compose_wrapper(f"""
if [[ "$*" == *up* && ! -f {marker} ]]; then touch {marker}; exit 1; fi
exec /usr/bin/docker-compose.real "$@" """)
    response = api("POST", "/system/restore", json={"tenant": name, "backup_file": backup})
    pathlib.Path(marker).unlink(missing_ok=True)
    assert response.status_code == 400
    wait_healthy(name)
    assert config(name)["PASSWORD"] == password
    assert stored(name) == 500, "rollback lost the data from before the restore"


@pytest.mark.parametrize("payload", ['$(touch /tmp/pwned)', 'x"; touch /tmp/pwned; echo "'])
def test_backup_rejects_command_injection(payload):
    response = api("POST", "/system/backup", json={"tenant": payload})
    assert response.status_code in (400, 422)
    assert not pathlib.Path("/tmp/pwned").exists()


def test_restore_rejects_escape_from_tenants_folder():
    marker = pathlib.Path("/var/cachepilot/ca/keep-me")
    marker.write_text("x")
    outside = pathlib.Path("/tmp/evil.tar.gz")
    empty = pathlib.Path("/tmp/empty")
    empty.mkdir(exist_ok=True)
    with tarfile.open(outside, "w:gz") as archive:
        archive.add(empty, arcname=".")
    response = api("POST", "/system/restore", json={"tenant": "../ca", "backup_file": str(outside)})
    assert response.status_code in (400, 422)
    assert marker.exists(), "the CA folder was replaced"
    marker.unlink()


def test_restore_rejects_absolute_backup_path(tenant):
    name = tenant("plain-only")
    fill(name)
    response = api("POST", "/system/restore",
                   json={"tenant": name, "backup_file": "/tmp/evil.tar.gz"})
    assert response.status_code in (400, 422)
    assert stored(name) == 500


def test_restore_refuses_archive_with_escaping_paths(tenant):
    name = tenant("plain-only")
    fill(name)
    target = BACKUPS / f"{name}_20200202_000000.tar.gz"
    source = pathlib.Path("/tmp/payload")
    source.write_text("x")
    with tarfile.open(target, "w:gz") as archive:
        archive.add(source, arcname="../../escaped")
    response = api("POST", "/system/restore", json={"tenant": name, "backup_file": target.name})
    assert response.status_code == 400
    assert not pathlib.Path("/var/cachepilot/escaped").exists()
    assert stored(name) == 500


def test_verify_backup_accepts_listed_file_name(tenant):
    name = tenant("plain-only")
    api("POST", "/system/backup", json={"tenant": name})
    file = api("GET", f"/system/backups/{name}").json()["data"]["backups"][0]["file"]
    assert api("POST", "/system/verify-backup", params={"backup_file": file}).status_code == 200


def test_disabled_backup_is_skipped(tenant):
    first, second = sorted([tenant("plain-only"), tenant("plain-only")])
    api("POST", f"/system/backup/disable/{second}")
    sh("bash", "-c", """
        source /opt/cachepilot/cli/lib/common.sh
        source /opt/cachepilot/cli/lib/docker.sh
        source /opt/cachepilot/cli/lib/backup.sh
        backup_init; backup_auto_run""", env={"LIB_DIR": "/opt/cachepilot/cli/lib"})
    assert list(BACKUPS.glob(f"{first}_*.tar.gz"))
    assert not list(BACKUPS.glob(f"{second}_*.tar.gz"))


# --- Findings 8, 16: update, renewal, TLS ------------------------------------

def test_update_all_reaches_every_tenant_and_keeps_data(tenant):
    names = [tenant("plain-only"), tenant("tls-only")]
    for name in names:
        fill(name)
    started = {n: sh("docker", "inspect", "-f", "{{.State.StartedAt}}", f"redis-{n}").stdout
               for n in names}
    cli("update", "all", timeout=300)
    for name in names:
        wait_healthy(name)
        assert sh("docker", "inspect", "-f", "{{.State.StartedAt}}",
                  f"redis-{name}").stdout != started[name]
        assert stored(name) == 500


def expire_soon(name):
    certs = TENANTS / name / "certs"
    csr = sh("openssl", "req", "-new", "-key", str(certs / "redis.key"), "-subj", "/CN=x").stdout
    result = subprocess.run(
        ["openssl", "x509", "-req", "-days", "5", "-CA", CA, "-CAkey", "/var/cachepilot/ca/ca.key",
         "-CAcreateserial", "-out", str(certs / "redis.crt")],
        input=csr, text=True, capture_output=True)
    assert result.returncode == 0, result.stderr


def cert_days(name):
    out = sh("openssl", "x509", "-in", str(TENANTS / name / "certs" / "redis.crt"),
             "-noout", "-enddate").stdout.split("=")[1].strip()
    end = time.mktime(time.strptime(out, "%b %d %H:%M:%S %Y %Z"))
    return (end - time.time()) / 86400


def test_renewal_reaches_every_tenant_and_keeps_data(tenant):
    names = [tenant("tls-only"), tenant("tls-only")]
    for name in names:
        fill(name)
        expire_soon(name)
    cli("renew-certs", "all", timeout=300)
    for name in names:
        assert cert_days(name) > 1000
        wait_healthy(name)
        assert stored(name) == 500


def test_handover_tls_settings_pass_hostname_check(tenant):
    name = tenant("tls-only")
    context = ssl.create_default_context(cafile=CA)
    context.check_hostname = True
    with socket.create_connection((HOST, int(config(name)["PORT_TLS"])), timeout=5) as raw:
        with context.wrap_socket(raw, server_hostname=HOST) as secured:
            secured.sendall(f"AUTH {config(name)['PASSWORD']}\r\nPING\r\n".encode())
            time.sleep(0.3)
            assert b"PONG" in secured.recv(200)


# --- Findings 1, 10, 18: cron and monitoring ---------------------------------

def test_cron_runs_maintenance_for_real(tenant):
    name = tenant("plain-only")
    # The sandbox has no systemd
    sh("bash", "-c", "systemctl() { service cron status || service cron start; }; export -f systemctl;"
       " bash /opt/cachepilot/install/scripts/setup-cron.sh")
    lines = pathlib.Path("/etc/cron.d/cachepilot").read_text().splitlines()
    job = next(l for l in lines if "cron-maintenance.sh" in l).split(None, 5)
    log = job[5].split(">>")[1].split()[0]
    pathlib.Path(log).unlink(missing_ok=True)  # the real job may have run before
    assert job[5].startswith("root ")
    pathlib.Path("/etc/cron.d/e2e").write_text(
        "SHELL=/bin/bash\nPATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin\n"
        f"* * * * * {job[5]}\n")
    pathlib.Path("/etc/cron.d/e2e").chmod(0o644)
    sh("service", "cron", "reload", check=False)
    try:
        deadline = time.time() + 150
        while time.time() < deadline:
            if pathlib.Path(log).exists() and "Maintenance Complete" in pathlib.Path(log).read_text():
                break
            time.sleep(3)
        else:
            raise AssertionError("cron never finished maintenance")
    finally:
        pathlib.Path("/etc/cron.d/e2e").unlink()
    assert list(BACKUPS.glob(f"{name}_*.tar.gz"))
    assert list(pathlib.Path("/var/log/cachepilot/metrics").glob(f"{name}_*.jsonl"))


def test_maintenance_survives_old_files_and_keeps_going(tenant):
    name = tenant("plain-only")
    metrics = pathlib.Path("/var/log/cachepilot/metrics")
    metrics.mkdir(exist_ok=True)
    (metrics / "gone_2020-01-01.jsonl").write_text("{}\n")
    result = sh("bash", "/opt/cachepilot/scripts/cron-maintenance.sh", check=False, timeout=200)
    assert result.returncode == 0, result.stdout[-800:] + result.stderr[-800:]
    assert "Maintenance Complete" in result.stdout
    assert not (metrics / "gone_2020-01-01.jsonl").exists()


@pytest.mark.parametrize("mode", MODES)
def test_health_endpoint_reports_a_healthy_tenant_correctly(tenant, mode):
    name = tenant(mode)
    time.sleep(9)  # past the status cache
    data = api("GET", "/monitoring/health").json()["data"]
    assert not [issue for issue in data["issues"] if name in issue], data["issues"]
    assert data["status"] != "unhealthy"


def test_tenant_status_is_fast(tenant):
    name = tenant("plain-only")
    start = time.time()
    assert api("GET", f"/tenants/{name}").status_code == 200
    assert time.time() - start < 1.5


def test_failing_health_check_raises_alert(tenant):
    name = tenant("tls-only")
    cert = TENANTS / name / "certs" / "redis.crt"
    good = cert.read_bytes()
    history = pathlib.Path("/var/log/cachepilot/alerts/history.json")
    # A CA about to expire makes the system critical.
    ca = pathlib.Path(CA)
    ca_good = ca.read_bytes()
    sh("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
       "-keyout", "/tmp/expired.key", "-out", CA, "-subj", "/CN=expired")
    try:
        result = sh("bash", "/opt/cachepilot/scripts/cron-maintenance.sh", check=False, timeout=200)
    finally:
        ca.write_bytes(ca_good)
        cert.write_bytes(good)
    assert "System health: UNHEALTHY" in result.stdout, result.stdout[:500]
    assert "System health check failed" in history.read_text()


def test_metrics_endpoint_reads_dated_files(tenant):
    name = tenant("plain-only")
    sh("bash", "-c", f"""
        source /opt/cachepilot/cli/lib/common.sh
        source /opt/cachepilot/cli/lib/docker.sh
        source /opt/cachepilot/cli/lib/alerts.sh
        source /opt/cachepilot/cli/lib/monitoring.sh
        collect_tenant_metrics {name}""", env={"LIB_DIR": "/opt/cachepilot/cli/lib"})
    file = next(pathlib.Path("/var/log/cachepilot/metrics").glob(f"{name}_*.jsonl"))
    with file.open("a") as out:
        out.write("{broken line\n")
    metrics = api("GET", f"/monitoring/metrics/{name}").json()["data"]["metrics"]
    assert len(metrics) == 1 and metrics[0]["tenant"] == name


def test_stats_do_not_report_fake_zeros():
    data = api("GET", "/monitoring/stats").json()["data"]
    for field in ("total_clients", "total_keys", "total_connections", "total_memory_limit"):
        assert field not in data


def test_resolve_alert_survives_parallel_writes():
    history = pathlib.Path("/var/log/cachepilot/alerts/history.json")
    history.parent.mkdir(exist_ok=True)
    ids = [f"a{i}" for i in range(20)]
    history.write_text(json.dumps(
        [{"id": i, "severity": "info", "resolved": False} for i in ids]))
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        results = list(pool.map(lambda i: api("POST", f"/monitoring/alerts/{i}/resolve"), ids))
    assert all(r.status_code == 200 for r in results)
    alerts = json.loads(history.read_text())
    assert all(a["resolved"] for a in alerts)
    history.write_text("[]")


# --- Findings 9, 11, 12: API exposure and load -------------------------------

def test_revoking_an_api_key_keeps_the_file_private():
    path = pathlib.Path("/etc/cachepilot/api-keys.json")
    keys = json.loads(path.read_text())
    keys["e2e-revoke-hash"] = {"name": "e2e-revoke", "permissions": ["*"], "created": 0,
                               "last_used": None, "request_count": 0}
    path.write_text(json.dumps(keys))
    cli("api", "key", "revoke", "e2e-revoke")
    assert "e2e-revoke" not in path.read_text()
    assert path.stat().st_mode & 0o777 == 0o600


def test_api_listens_only_on_localhost():
    assert "127.0.0.1:8000" in sh("ss", "-tln").stdout
    assert "0.0.0.0:8000" not in sh("ss", "-tln").stdout


def test_private_network_reaches_the_api_and_others_do_not():
    url = f"http://{HOST}:8000/api/v1"
    assert httpx.get(f"{url}/tenants", headers={"X-API-Key": KEY}).status_code == 200
    assert httpx.get(f"{url}/tenants").status_code == 401
    with pytest.raises(httpx.ConnectError):
        httpx.get("http://10.99.0.2:8000/api/v1/health")


@pytest.mark.parametrize("path", ["/api/docs", "/api/openapi.json"])
def test_api_docs_are_hidden(path):
    assert httpx.get(f"{BASE}{path}").status_code == 404


def test_invented_forwarded_address_does_not_bypass_rate_limit():
    url = f"{BASE}/api/v1/ratelimit-probe"
    codes = [httpx.get(url, headers={"X-Forwarded-For": f"1.2.{i // 250}.{i % 250}"}).status_code
             for i in range(1100)]  # sandbox-init.sh sets the limit to 1000
    assert 429 in codes


def test_failed_login_logs_the_real_address():
    httpx.get(f"{BASE}/api/v1/tenants", headers={"X-API-Key": "wrong"})
    log = pathlib.Path("/var/log/api.log").read_text()
    lines = [l for l in log.splitlines() if "auth_failure" in l]
    assert lines and "'ip_address': '127.0.0.1'" in lines[-1]


def test_slow_operation_does_not_block_other_requests(tenant, compose_wrapper):
    name = tenant("plain-only")
    compose_wrapper('sleep 8\nexec /usr/bin/docker-compose.real "$@"')
    worker = threading.Thread(target=api, args=("POST", f"/tenants/{name}/restart"))
    worker.start()
    time.sleep(1)
    start = time.time()
    assert api("GET", "/health", headers={}).status_code == 200
    took = time.time() - start
    worker.join()
    assert took < 2, f"/health took {took:.1f}s during a slow request"


def test_parallel_creates_get_different_ports():
    names = [f"eparallel{i}" for i in "abcd"]
    body = lambda n: {"tenant_name": n, "maxmemory_mb": 64, "docker_limit_mb": 128}
    try:
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            results = list(pool.map(lambda n: api("POST", "/tenants", json=body(n)), names))
        assert all(r.status_code == 200 for r in results), [r.text for r in results]
        ports = {config(n)["PORT_TLS"] for n in names}
        assert len(ports) == 4
    finally:
        for name in names:
            cli("rm", name, "--force", check=False)


# --- Findings 13, 14 are covered above. UI ---------------------------------

def test_ui_refuses_wrong_key_and_shows_health():
    from playwright.sync_api import sync_playwright
    with sync_playwright() as driver:
        browser = driver.chromium.launch(args=["--no-sandbox"])
        page = browser.new_page()
        page.goto(BASE)
        field = page.locator('input[type="password"]')
        field.fill("wrong-key")
        field.press("Enter")
        page.get_by_text("Invalid API key").wait_for(timeout=8000)

        field.fill(KEY)
        field.press("Enter")
        field.wait_for(state="detached", timeout=8000)
        page.goto(f"{BASE}/health")
        page.get_by_text("Total Memory Used").wait_for(timeout=8000)
        body = page.inner_text("body")
        assert "Total Clients" not in body and "Total Keys" not in body
        browser.close()


# --- Live migration rehearsal ------------------------------------------------

LEGACY_HEALTHCHECK = ('["CMD", "redis-cli", "--tls", "--cacert", "/certs/ca.crt", '
                      '"--cert", "/certs/redis.crt", "--key", "/certs/redis.key", '
                      '"-a", "{password}", "PING"]')


def make_legacy(name, port):
    """Rewrites a tenant into the broken layout the live server has today."""
    cfg = config(name)
    path = TENANTS / name / "docker-compose.yml"
    lines = path.read_text().splitlines()
    out = []
    for line in lines:
        if line.strip().startswith('- "10.99.0.1:') and ":6379" not in line and ":6380" not in line:
            out.append(line)
        elif line.strip().startswith('- "10.99.0.1:7'):
            if not any(":6379\"" in l for l in out):
                out.append(f'      - "10.99.0.1:{port}:6379"')
        elif line.strip().startswith("test:"):
            out.append("      test: " + LEGACY_HEALTHCHECK.format(password=cfg["PASSWORD"]))
        else:
            out.append(line)
    path.write_text("\n".join(out) + "\n")
    subprocess.run(["docker-compose", "up", "-d", "--force-recreate", "--no-deps", "redis"],
                   cwd=TENANTS / name, check=True, capture_output=True)


@pytest.mark.parametrize("mode", ["dual-mode", "plain-only"])
def test_migration_keeps_every_key_and_recreates_only_redis(tenant, mode):
    name = tenant(mode)
    api("POST", f"/tenants/{name}/redisinsight/enable")
    wait_healthy(name)
    cfg = config(name)
    make_legacy(name, cfg["PORT_TLS"] or cfg["PORT_PLAIN"])
    conf = TENANTS / name / "redis.conf"
    conf.write_text(conf.read_text().replace("timeout 3600", "timeout 60") + "io-threads 4\nio-threads-do-reads yes\n")
    time.sleep(1)
    fill(name)
    other = {c: sh("docker", "inspect", "-f", "{{.Id}}", f"{c}-{name}").stdout
             for c in ("redisinsight", "nginx")}

    sh("bash", "/opt/cachepilot/install/scripts/migrate-compose-v2.sh", name)

    wait_healthy(name)
    assert stored(name) == 500
    assert_ports_match_mode(name)
    assert "io-threads" not in conf.read_text() and "\ntimeout 3600\n" in conf.read_text()
    slow_start = sh("docker", "exec", f"redis-{name}", "cat", "/proc/sys/net/ipv4/tcp_slow_start_after_idle")
    assert slow_start.stdout.strip() == "0"
    assert not (TENANTS / name / "data" / "dump.rdb").exists()
    for container, cid in other.items():
        assert sh("docker", "inspect", "-f", "{{.Id}}", f"{container}-{name}").stdout == cid


def test_migration_rolls_back_when_new_container_is_unhealthy(tenant, compose_wrapper):
    name = tenant("plain-only")
    fill(name)
    path = TENANTS / name / "docker-compose.yml"
    before = path.read_text()
    marker = "/tmp/compose-broke-once"
    compose_wrapper(f"""
if [[ "$*" == *force-recreate* && ! -f {marker} ]]; then
    touch {marker}
    sed -i -E 's/^( +test: ).*/\\1["CMD", "false"]/' docker-compose.yml
fi
exec /usr/bin/docker-compose.real "$@" """)
    try:
        result = sh("bash", "/opt/cachepilot/install/scripts/migrate-compose-v2.sh", name, check=False)
    finally:
        pathlib.Path(marker).unlink(missing_ok=True)
    assert result.returncode != 0
    assert path.read_text() == before
    wait_healthy(name)
    assert stored(name) == 500, "rollback lost data"
    assert (TENANTS / name / "dump.pre-migration.rdb").exists()
    assert not (TENANTS / name / "data" / "dump.rdb").exists()


def test_migration_aborts_when_save_fails(tenant, compose_wrapper):
    name = tenant("plain-only")
    fill(name)
    before = (TENANTS / name / "docker-compose.yml").read_text()
    data = TENANTS / name / "data"
    mode = data.stat().st_mode
    data.chmod(0o000)
    sh("docker", "exec", f"redis-{name}", "chmod", "000", "/data", check=False)
    try:
        result = sh("bash", "/opt/cachepilot/install/scripts/migrate-compose-v2.sh", name, check=False)
    finally:
        data.chmod(mode)
        sh("docker", "exec", f"redis-{name}", "chmod", "755", "/data", check=False)
    assert result.returncode != 0
    assert (TENANTS / name / "docker-compose.yml").read_text() == before
    assert stored(name) == 500
