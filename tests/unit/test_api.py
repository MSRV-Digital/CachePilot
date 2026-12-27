import json
from types import SimpleNamespace

import pytest
from pydantic import ValidationError as ModelError

from api.middleware.security import RateLimitMiddleware, get_client_ip
from api.models import TenantCreateRequest, TenantUpdateRequest
from api.services import backup_service as backup_module
from api.services import monitoring_service as monitoring_module
from api.services import tenant_service as tenant_module
from api.utils.input_sanitization import (ValidationError, sanitize_tenant_name,
                                          validate_backup_name)

ROTATE_OUTPUT = """[INFO] [common] Password rotated for tenant: shop
New password: Abc123xyz
New handover package: /var/cachepilot/tenants/shop/handover/shop-handover.zip
"""


def fake_cli(monkeypatch, module, ok=True, stdout="", stderr=""):
    calls = []

    def execute(command, *args, **kwargs):
        calls.append((command, *args))
        return ok, stdout, stderr

    monkeypatch.setattr(module.executor, "execute", execute)
    return calls


def test_rotation_returns_the_password_not_the_last_path(monkeypatch):
    fake_cli(monkeypatch, tenant_module, stdout=ROTATE_OUTPUT)
    result = tenant_module.tenant_service.rotate_password("shop")
    assert result["data"]["new_password"] == "Abc123xyz"


def test_rotation_reports_unreadable_output(monkeypatch):
    fake_cli(monkeypatch, tenant_module, stdout="something else: x")
    assert tenant_module.tenant_service.rotate_password("shop")["success"] is False


def test_memory_update_uses_the_real_cli_command(monkeypatch):
    calls = fake_cli(monkeypatch, tenant_module)
    updates = TenantUpdateRequest(maxmemory_mb=128, docker_limit_mb=256)
    tenant_module.tenant_service.update_tenant("shop", updates)
    assert calls == [("set-mem", "shop", "128", "256")]


@pytest.mark.parametrize("name", ["ab", "1abc", "abc-", "a--b", "Abc", "a" * 64, "admin", "root"])
def test_new_tenant_name_is_refused(name):
    with pytest.raises(ValidationError):
        sanitize_tenant_name(name)


def test_good_tenant_name_passes():
    assert sanitize_tenant_name("cms-admins-test") == "cms-admins-test"


def test_models_refuse_custom_password_and_partial_update():
    with pytest.raises(ModelError):
        TenantCreateRequest(tenant_name="shop", password="x")
    with pytest.raises(ModelError):
        TenantUpdateRequest(maxmemory_mb=96)


def test_docker_limit_must_be_above_redis_limit():
    with pytest.raises(ModelError):
        TenantUpdateRequest(maxmemory_mb=512, docker_limit_mb=512)


@pytest.mark.parametrize("name", ["/tmp/x.tar.gz", "../x.tar.gz", "a/b.tar.gz", "x.sh"])
def test_bad_backup_names_are_refused(name):
    with pytest.raises(ValidationError):
        validate_backup_name(name)


def test_restore_refuses_backup_of_another_tenant(monkeypatch):
    calls = fake_cli(monkeypatch, backup_module)
    result = backup_module.backup_service.restore_backup("shop", "other_20260101_000000.tar.gz")
    assert result["success"] is False and calls == []


def test_restore_goes_through_the_cli(monkeypatch):
    calls = fake_cli(monkeypatch, backup_module)
    backup_module.backup_service.restore_backup("shop", "shop_20260101_000000.tar.gz")
    assert calls == [("restore", "shop", "shop_20260101_000000.tar.gz", "--yes")]


def request_from(peer, **headers):
    return SimpleNamespace(client=SimpleNamespace(host=peer), headers=headers)


def test_forwarded_for_is_never_trusted():
    fake = request_from("127.0.0.1", **{"X-Forwarded-For": "6.6.6.6"})
    assert get_client_ip(fake) == "127.0.0.1"


def test_real_ip_is_used_only_from_local_nginx():
    assert get_client_ip(request_from("127.0.0.1", **{"X-Real-IP": "9.9.9.9"})) == "9.9.9.9"
    assert get_client_ip(request_from("8.8.8.8", **{"X-Real-IP": "9.9.9.9"})) == "8.8.8.8"


def test_rate_limit_stops_at_the_limit_and_forgets_old_clients(monkeypatch):
    clock = SimpleNamespace(now=1000.0)
    monkeypatch.setattr("api.middleware.security.time.time", lambda: clock.now)
    limiter = RateLimitMiddleware(None, default_limit=3, default_window=60)
    results = [limiter._check_rate_limit("1.1.1.1", "/a") for _ in range(4)]
    assert results == [True, True, True, False]
    for i in range(500):
        limiter._check_rate_limit(f"2.2.{i}.1", "/a")
    clock.now += 200
    limiter._check_rate_limit("3.3.3.3", "/a")
    assert list(limiter.requests) == ["3.3.3.3:/a"]


def test_metrics_read_dated_files_and_skip_bad_lines(tmp_path, monkeypatch):
    from datetime import datetime, timezone
    metrics = tmp_path / "metrics"
    metrics.mkdir()
    now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    (metrics / "shop_2026-11-04.jsonl").write_text(
        json.dumps({"timestamp": now, "tenant": "shop"}) + "\n{broken\n"
        + json.dumps({"timestamp": "2001-01-01T00:00:00Z"}) + "\n")
    (metrics / "shop-two_2026-11-04.jsonl").write_text(json.dumps({"timestamp": now}) + "\n")
    service = monitoring_module.monitoring_service
    monkeypatch.setattr(service, "settings", SimpleNamespace(logs_dir=str(tmp_path)))
    assert len(service.get_tenant_metrics("shop", 24)["data"]["metrics"]) == 1


def test_status_results_are_shared_and_failures_are_not_kept():
    calls = []

    class Service:
        @monitoring_module.cached(60)
        def read(self):
            calls.append(1)
            return {"success": len(calls) > 1}

    service = Service()
    assert service.read() == {"success": False}
    assert service.read() == {"success": True}
    assert service.read() == {"success": True}
    assert len(calls) == 2


def test_status_is_the_tenant_status_not_the_last_section():
    output = """Status: RUNNING

Certificate:
  Status: OK

RedisInsight:
  Status: ENABLED
"""
    assert tenant_module.tenant_service._parse_status(output)["status"] == "RUNNING"


def test_cli_colors_do_not_reach_clients():
    from api.utils.executor import ANSI_CODES
    assert ANSI_CODES.sub("", "\x1b[0;31m[ERROR]\x1b[0m exists") == "[ERROR] exists"


def test_resolve_alert_rewrites_the_file_whole(tmp_path, monkeypatch):
    alerts = tmp_path / "alerts"
    alerts.mkdir()
    (alerts / "history.json").write_text(json.dumps([{"id": "a"}, {"id": "b"}]))
    service = monitoring_module.monitoring_service
    monkeypatch.setattr(service, "settings", SimpleNamespace(logs_dir=str(tmp_path)))
    assert service.resolve_alert("a")["success"]
    saved = json.loads((alerts / "history.json").read_text())
    assert saved[0]["resolved"] is True and "resolved" not in saved[1]
    assert not (alerts / "history.json.tmp").exists()


def test_list_shows_the_open_port_and_sorts_by_name(monkeypatch, tmp_path):
    for name, mode in (("shop", "plain-only"), ("blog", "tls-only")):
        (tmp_path / name).mkdir()
        (tmp_path / name / "config.env").write_text(
            f"SECURITY_MODE={mode}\nPORT_TLS=7300\nPORT_PLAIN=7600\n")
    monkeypatch.setattr(tenant_module.tenant_service, "settings",
                        SimpleNamespace(tenants_dir=str(tmp_path)))
    tenants = tenant_module.tenant_service.list_tenants()["data"]["tenants"]
    assert [(t["tenant"], t["port"]) for t in tenants] == [("blog", "7300"), ("shop", "7600")]


def test_cgroup_memory_leaves_out_file_cache(monkeypatch, tmp_path):
    group = tmp_path / "docker" / "abc"
    group.mkdir(parents=True)
    (group / "memory.current").write_text("100\n")
    (group / "memory.stat").write_text("anon 60\ninactive_file 30\n")
    monkeypatch.setattr(monitoring_module, "CGROUP_ROOT", tmp_path)
    assert monitoring_module.cgroup_memory("abc") == 70
    assert monitoring_module.cgroup_memory("gone") is None
