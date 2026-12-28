"""Runs the Bash CLI against a copy whose paths point into a temp folder. Docker is a stub."""
import json
import os
import re
import shutil
import subprocess
import tarfile
import time

import pytest

from conftest import ROOT

INFO = """# Server\r
uptime_in_seconds:93784\r
connected_clients:3\r
used_memory:{memory}\r
used_memory_peak:2097152\r
total_commands_processed:77\r
keyspace_hits:3\r
keyspace_misses:1\r
evicted_keys:0\r
expired_keys:4\r
db0:keys=12,expires=0,avg_ttl=0\r
"""

DOCKER = r"""#!/usr/bin/env bash
# Containers are files in $SANDBOX/containers with their status as content.
cd "$SANDBOX/containers"
echo "$*" >> "$SANDBOX/docker.log"
case "$1" in
    ps)
        for name in *; do
            [[ -f $name ]] || continue
            status=$(< "$name")
            [[ "$*" == *" -a "* || $status == Up* ]] || continue
            line=$name
            [[ "$*" != *Status* ]] || line="$name $status"
            echo "$line"
        done ;;
    exec)
        [[ "$*" != *SAVE* ]] || { echo OK; echo dump > "$SANDBOX/tenants/${4#redis-}/data/dump.rdb"; exit; }
        [[ ! -e $SANDBOX/redis-down ]] || exit 1
        cat "$SANDBOX/info" ;;
    inspect) [[ "$*" != *State.Status* ]] || echo -n "running "; echo healthy ;;
    rm) rm -f "${@:3}" ;;
esac
"""

COMPOSE = r"""#!/usr/bin/env bash
name=${PWD##*/}
echo "$name $*" >> "$SANDBOX/compose.log"
[[ ! -e $SANDBOX/compose-fails ]] || exit 1
case "$1" in
    up)
        echo "Up 1 second (healthy)" > "$SANDBOX/containers/redis-$name"
        if grep -q nginx: docker-compose.yml; then echo Up > "$SANDBOX/containers/nginx-$name"; fi ;;
    down) rm -f "$SANDBOX/containers/"*"-$name" ;;
esac
"""


class Sandbox:
    def __init__(self, root):
        self.root = root
        self.tenants = root / "tenants"
        self.logs = root / "logs"
        self.backups = root / "backups"
        self.system = root / "etc" / "system.yaml"
        for name in ("tenants", "logs", "backups", "etc", "containers", "bin", "ca", "scripts"):
            (root / name).mkdir()
        shutil.copytree(ROOT / "cli", root / "cli")
        shutil.copy(ROOT / "scripts" / "cron-maintenance.sh", root / "scripts")
        for path in (ROOT / "config").glob("*.yaml"):
            shutil.copy(path, root / "etc")
        for path in [*(root / "cli").rglob("*"), *(root / "etc").iterdir(), *(root / "scripts").iterdir()]:
            if path.is_file():
                path.write_text(self.relocate(path.read_text()))
        for name, text in (("docker", DOCKER), ("docker-compose", COMPOSE), ("sleep", "#!/bin/sh\n"),
                           ("systemctl", "#!/bin/sh\nexit 1\n"), ("chown", "#!/bin/sh\n")):
            (root / "bin" / name).write_text(text)
            (root / "bin" / name).chmod(0o755)
        self.set_memory(1048576)

    def relocate(self, text):
        for real, fake in (("/etc/cachepilot", "etc"), ("/var/log/cachepilot", "logs"),
                           ("/var/cachepilot", ""), ("/run/lock", ""),
                           ("/usr/local/bin/cachepilot", "cli/cachepilot"), ("/opt/cachepilot", "")):
            text = text.replace(real, f"{self.root}/{fake}".rstrip("/"))
        return text

    def set_memory(self, used):
        (self.root / "info").write_text(INFO.format(memory=used), newline="")

    def run(self, *command, stdin="", check=True, **env):
        result = subprocess.run(command, input=stdin, text=True, capture_output=True, cwd=self.root, env={
            "PATH": f"{self.root}/bin:/usr/bin:/bin:/usr/sbin:/sbin", "SANDBOX": str(self.root),
            "HOME": str(self.root), "LANG": os.environ.get("LANG", "C.UTF-8"), **env})
        assert not check or result.returncode == 0, result.stdout + result.stderr
        return result

    def cli(self, *args, **kwargs):
        return self.run("bash", str(self.root / "cli" / "cachepilot"), *args, **kwargs)

    def bash(self, code, **kwargs):
        libs = "common docker certs tenant alerts health monitoring handover nginx redisinsight backup"
        prelude = f"set -euo pipefail\nLIB_DIR={self.root}/cli/lib\n" + "".join(
            f"source $LIB_DIR/{lib}.sh\n" for lib in libs.split())
        return self.run("bash", "-c", prelude + code, **kwargs)

    def tenant(self, name, mode="plain-only", running=True, **extra):
        folder = self.tenants / name
        for sub in ("data", "certs", "handover"):
            (folder / sub).mkdir(parents=True)
        values = {"TENANT": name, "SECURITY_MODE": mode, "PERSISTENCE_MODE": "memory-only",
                  "PORT_TLS": "" if mode == "plain-only" else 7300,
                  "PORT_PLAIN": "" if mode == "tls-only" else 7600, "PASSWORD": "geheim123",
                  "MAXMEMORY": 64, "DOCKER_LIMIT": 128, "CREATED": "2026-01-02T03:04:05+01:00",
                  "INSIGHT_PORT": 0, "BACKUP_ENABLED": "true", "BACKUP_SCHEDULE": "daily", **extra}
        (folder / "config.env").write_text("".join(f"{k}={v}\n" for k, v in values.items()))
        (folder / "redis.conf").write_text('save ""\nmaxmemory 64mb\n')
        (folder / "docker-compose.yml").write_text("services:\n")
        if running:
            (self.root / "containers" / f"redis-{name}").write_text("Up 3 hours (healthy)")
        return folder

    def certificate(self, target, days):
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", str(days),
                        "-keyout", "/dev/null", "-out", str(target), "-subj", "/CN=x"],
                       check=True, capture_output=True)

    def alerts(self):
        return json.loads((self.logs / "alerts" / "history.json").read_text())


@pytest.fixture
def box(tmp_path):
    return Sandbox(tmp_path)


@pytest.mark.parametrize("name", ["", ".", "..", "../backups", "one/", "ONE", "-one"])
@pytest.mark.parametrize("command", [["rm", "--force"], ["stop"], ["set-mem", "64", "128"], ["backup-enable"],
                                     ["backup"], ["restore", "x.tar.gz", "--yes"], ["insight-enable"], ["handover"]])
def test_names_that_are_no_tenant_change_nothing(box, name, command):
    box.tenant("one")
    (box.backups / "one_20260101_000000.tar.gz").write_text("keep")
    result = box.cli(command[0], name, *command[1:], check=False)
    assert result.returncode != 0
    assert "does not exist" in result.stderr
    assert (box.tenants / "one" / "config.env").exists()
    assert (box.backups / "one_20260101_000000.tar.gz").exists()
    assert not (box.tenants / "config.env").exists()


def test_rm_removes_only_the_tenant_and_closes_its_alerts(box):
    box.tenant("one")
    box.tenant("two")
    box.bash('alert_create warning "Backup failed" x one; alert_create warning "Backup failed" x two')
    box.cli("rm", "one", stdin="yes\n")
    assert [path.name for path in box.tenants.iterdir()] == ["two"]
    assert {alert["tenant"]: alert["resolved"] for alert in box.alerts()} == {"one": True, "two": False}


def test_log_files_hold_one_valid_json_object_per_line(box):
    box.tenant("one")
    box.cli("stop", "one")
    box.bash(r'log_warn t "quote \" backslash \\ $(printf "\033[31mred") password=abc rediss://:pw1@host"')
    for name in ("cachepilot.log", "audit.log"):
        lines = [json.loads(line) for line in (box.logs / name).read_text().splitlines()]
        assert lines
    assert "abc" not in lines[-1]["action"]
    text = (box.logs / "cachepilot.log").read_text()
    assert "abc" not in text and "pw1" not in text and "red" in text


@pytest.mark.parametrize("config", [
    'email:\n  enabled: true\n  to: "a@example.com"\nwebhook:\n  enabled: true\n  url: "http://hook"\n',
    'notifications:\n  email_enabled: true\n  email_to: "a@example.com"\n  webhook_enabled: true\n  webhook_url: "http://hook"\n'])
def test_alerts_notify_once_and_close_themselves(box, config):
    (box.root / "etc" / "monitoring-config.yaml").write_text(config)
    for name in ("mail", "curl"):
        (box.root / "bin" / name).write_text(f'#!/bin/bash\n{{ echo "$@"; cat; }} >> "$SANDBOX/{name}.log"\n')
        (box.root / "bin" / name).chmod(0o755)
    box.tenant("one")
    box.set_memory(60 * 1048576)
    box.bash("collect_all_metrics")
    box.set_memory(62 * 1048576 - 1)
    box.bash("collect_all_metrics; collect_all_metrics")
    high, critical = box.alerts()
    assert (high["title"], high["resolved"]) == ("Memory usage high", True)
    assert (critical["title"], critical["resolved"], critical["tenant"]) == ("Memory usage critical", False, "one")
    mail = (box.root / "mail.log").read_text()
    assert mail.count("a@example.com") == 2
    assert "Tenant one memory usage at 93%" in mail
    hook = (box.root / "curl.log").read_text()
    assert hook.count("http://hook") == 2 and '"title":"Memory usage critical"' in hook
    box.set_memory(1048576)
    box.bash("collect_all_metrics")
    assert all(alert["resolved"] and alert["resolved_at"] for alert in box.alerts())
    assert json.loads(box.cli("alerts").stdout) == [alert for alert in box.alerts() if not alert["resolved"]]


def test_alert_cleanup_keeps_open_and_recent_alerts(box):
    box.bash("alert_init")
    entry = {"title": "t", "tenant": None, "severity": "info", "message": "m"}
    (box.logs / "alerts" / "history.json").write_text(json.dumps([
        {**entry, "id": "old", "resolved": True, "resolved_at": "2020-01-01T00:00:00Z"},
        {**entry, "id": "open", "resolved": False, "resolved_at": None},
        {**entry, "id": "new", "resolved": True, "resolved_at": "2999-01-01T00:00:00.5+00:00"}]))
    box.bash("alert_cleanup 30")
    assert [alert["id"] for alert in box.alerts()] == ["open", "new"]


def test_backup_rotation_keeps_the_whole_retention_time(box):
    box.tenant("one")
    now = time.time()
    names = []
    for quarter in range(45 * 4):
        name = time.strftime("one_%Y%m%d_%H%M%S.tar.gz", time.localtime(now - quarter * 6 * 3600))
        (box.backups / name).write_text("x")
        names.append(name)
    (box.backups / "two_20200101_000000.tar.gz").write_text("x")
    box.bash("backup_init; backup_cleanup one")
    left = {path.name for path in box.backups.iterdir()}
    assert "two_20200101_000000.tar.gz" in left
    assert set(names[:28]) <= left
    days = {name[4:12] for name in left if name.startswith("one")}
    assert len(days) == 31
    assert len(left) < 60


def test_backup_is_checked_private_and_restores_only_its_own_tenant(box):
    box.tenant("one")
    box.tenant("two")
    box.bash("""export_tenant() { echo dump > "$TENANTS_DIR/$1/data/dump.rdb"; }
        backup_init; backup_create one""")
    archive, = box.backups.iterdir()
    assert archive.stat().st_mode & 0o777 == 0o600
    with tarfile.open(archive) as tar:
        assert "./data/dump.rdb" in tar.getnames()
    result = box.cli("restore", "two", archive.name, "--yes", check=False)
    assert result.returncode != 0 and "another tenant" in result.stderr
    assert "TENANT=two" in (box.tenants / "two" / "config.env").read_text()
    archive.write_bytes(archive.read_bytes()[:-20])
    assert box.cli("verify-backup", archive.name, check=False).returncode != 0


def test_failed_backup_raises_an_alert_and_leaves_no_file(box):
    box.tenant("bad")
    box.tenant("good")
    code = """export_tenant() { [[ $1 != "${BAD:-}" ]]; }
        backup_init; backup_auto_run"""
    assert box.bash(code, check=False, BAD="bad").returncode != 0
    assert [path.name[:5] for path in box.backups.iterdir()] == ["good_"]
    alert, = box.alerts()
    assert (alert["title"], alert["tenant"]) == ("Backup failed", "bad")
    box.bash(code)
    assert box.alerts()[0]["resolved"]


def test_backup_enable_does_not_repeat_lines(box):
    folder = box.tenant("one")
    box.cli("backup-enable", "one")
    box.cli("backup-enable", "one")
    assert (folder / "config.env").read_text().count("BACKUP_") == 2


@pytest.mark.parametrize("mode,port", [("plain-only", "7600"), ("dual-mode", "7300")])
def test_status(box, mode, port):
    folder = box.tenant("one", mode)
    if mode == "plain-only":
        (folder / "config.env").write_text((folder / "config.env").read_text().replace("PORT_TLS=", "PORT_TLS=7300"))
    box.certificate(folder / "certs" / "redis.crt", 40)
    output = box.cli("status", "one", "--no-stats").stdout
    for line in ("RUNNING", f"  Port: {port}\n", "Uptime: 1d 2h 3m", "Total Keys: 12", "Memory Used: 1.00MB",
                 "Hit Rate: 75.00%"):
        assert line in output
    assert re.search("Days Left: (39|40)", output)


def test_health_reports_crashed_but_not_stopped_tenants(box):
    box.certificate(box.root / "ca" / "ca.crt", 100)
    box.tenant("fine")
    box.tenant("off", running=False)
    assert json.loads(box.cli("health", "--json").stdout)["status"] == "healthy"
    folder = box.tenant("crashed", running=False)
    (box.root / "containers" / "redis-crashed").write_text("Exited (1) 2 hours ago")
    box.certificate(folder / "certs" / "redis.crt", 3)
    health = json.loads(box.cli("health", "--json").stdout)
    assert health["services"]["certificates"] == "critical"
    assert (health["total_tenants"], health["running_tenants"], health["unhealthy_tenants"]) == (3, 1, 1)
    assert "Tenant crashed: Container stopped unexpectedly" in health["issues"]
    assert re.search(r"crashed certificate expires in [23] days", health["issues"][0])


def test_statistics(box):
    stats = json.loads(box.cli("stats", "--json").stdout)
    assert (stats["total_tenants"], stats["running_tenants"]) == (0, 0)
    box.tenant("one")
    box.tenant("two", "tls-only")
    box.tenant("off", running=False)
    stats = json.loads(box.cli("stats", "--json").stdout)
    assert (stats["total_tenants"], stats["running_tenants"], stats["total_keys"]) == (3, 2, 24)
    assert (stats["total_memory_used"], stats["total_clients"], stats["available_ports"]) == (2097152, 6, 299)
    text = box.cli("stats").stdout
    assert re.search(r"^one +1\.00MB +3 *$", text, re.M) and re.search(r"^one +3 +1\.00MB *$", text, re.M)


def test_insight_enable_can_be_repeated_after_a_failure(box):
    folder = box.tenant("one")
    (box.root / "ca" / "ca.crt").write_text("ca")
    before = (folder / "config.env").read_text().replace("INSIGHT_PORT=0\n", "")
    (box.root / "compose-fails").touch()
    code = 'export_tenant() { :; }; enable_redisinsight one'
    assert box.bash(code, check=False).returncode != 0
    assert (folder / "config.env").read_text() == before
    (box.root / "compose-fails").unlink()
    assert box.bash(code + "; show_redisinsight_status one").stdout.count("Password: ") == 4
    config = (folder / "config.env").read_text()
    assert "INSIGHT_PORT=8300" in config


@pytest.mark.parametrize("mode", ["plain-only", "dual-mode", "tls-only"])
def test_handover_describes_only_the_open_ports(box, mode):
    (box.root / "ca" / "ca.crt").write_text("ca")
    box.tenant("aaa", INSIGHT_PORT=8300, INSIGHT_USER="admin", INSIGHT_PASS="secretpass")
    folder = box.tenant("one", mode)
    config = folder / "config.env"
    config.write_text(config.read_text().replace("INSIGHT_PORT=0\n", ""))
    box.bash("generate_handover aaa; generate_handover one; cd $TENANTS_DIR/one/handover; unzip -q one-handover.zip")
    texts = {path.name: path.read_text() for path in (folder / "handover" / "temp").iterdir()}
    everything = "".join(texts.values())
    assert "secretpass" not in everything
    assert ("7600" in everything) == (mode != "tls-only")
    assert ("7300" in everything) == (mode != "plain-only")
    assert ("redis-ca.pem" in everything) == (mode != "plain-only")
    assert not re.search(r"WP_REDIS_PORT', *\)", everything)


def test_certificates(box):
    folder = box.tenant("one", "tls-only")
    box.bash("generate_tenant_cert one")
    key = folder / "certs" / "redis.key"
    old = key.read_text()
    assert (box.root / "ca" / "ca.key").stat().st_mode & 0o777 == 0o600
    assert key.stat().st_mode & 0o777 == 0o644
    box.bash("renew_all_certs")
    assert key.read_text() == old

    # Renewed but not applied: the next run repeats only the restart
    box.certificate(folder / "certs" / "redis.crt", 3)
    (box.root / "compose-fails").touch()
    assert box.bash("renew_all_certs", check=False).returncode != 0
    new = key.read_text()
    assert new != old
    assert box.alerts()[0]["title"] == "Certificate renewal failed"
    (box.root / "compose-fails").unlink()
    box.bash("renew_all_certs")
    assert key.read_text() == new
    assert box.alerts()[0]["resolved"]
    assert not (folder / "certs" / ".restart-pending").exists()

    # Half a CA must not be replaced
    (box.root / "ca" / "ca.key").unlink()
    ca = (box.root / "ca" / "ca.crt").read_text()
    assert box.bash("generate_tenant_cert one", check=False).returncode != 0
    assert (box.root / "ca" / "ca.crt").read_text() == ca
    assert key.read_text() == new


@pytest.mark.parametrize("args", [["abc"], ["64", "64"], ["64", "$(id)"], ["-1", "5"]])
def test_new_refuses_bad_memory_values(box, args):
    assert "emory" in box.cli("new", "one", *args, check=False).stderr
    assert not (box.tenants / "one").exists()


def test_new_uses_the_configured_defaults_only_without_arguments(box):
    text = box.system.read_text().replace("persistence_mode: memory-only", "persistence_mode: persistent")
    box.system.write_text(text)
    box.cli("new", "one")
    box.cli("new", "two", "64", "128", "plain-only", "memory-only")
    assert "PERSISTENCE_MODE=persistent" in (box.tenants / "one" / "config.env").read_text()
    assert "PERSISTENCE_MODE=memory-only" in (box.tenants / "two" / "config.env").read_text()


def test_api_keys(box):
    keys = box.root / "etc" / "api-keys.json"
    keys.write_text(json.dumps({"h1": {"name": "one"}, "h2": {"name": "two"}}))
    assert "not found" in box.cli("api", "key", "revoke", "x' or '1", check=False).stderr
    assert "Invalid key name" in box.cli("api", "key", "generate", "a'b", check=False).stderr
    box.cli("api", "key", "revoke", "one")
    assert json.loads(keys.read_text()) == {"h2": {"name": "two"}}
    assert keys.stat().st_mode & 0o777 == 0o600


def test_maintenance_run(box):
    box.tenant("one")
    box.certificate(box.root / "ca" / "ca.crt", 1000)
    (box.root / "info").write_text(INFO.format(memory=5))
    result = box.run("bash", str(box.root / "scripts" / "cron-maintenance.sh"), check=False)
    log = next(box.logs.glob("maintenance-*.log")).read_text()
    assert "Maintenance Complete" in log, result.stdout + result.stderr + log
    assert "TLS-only=0, Dual=0, Plain=1" in log
    assert "Memory-only=1, Persistent=0" in log
    # The stub cannot export data, so the backup has to be reported as failed
    assert "Automated backups had errors" in log
    summary = [json.loads(line) for line in (box.logs / "cachepilot.log").read_text().splitlines()][-1]
    assert summary["details"]["memory_only"] == 1
