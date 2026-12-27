"""Drives the web interface in a real browser, against the real API.

Every test fails on a browser console error, an uncaught script error, or an
API answer of 500 or above, even when the page looks fine.
"""
import re
import uuid

import pytest
from playwright.sync_api import expect, sync_playwright

from conftest import BASE, KEY, TENANTS, api, cli, config, fill, rcli, stored, tenant, wait_healthy

TIMEOUT = 20_000
SLOW = 120_000


class Ui:
    def __init__(self, browser):
        self.context = browser.new_context()
        self.context.grant_permissions(["clipboard-read", "clipboard-write"], origin=BASE)
        self.page = self.context.new_page()
        self.page.set_default_timeout(TIMEOUT)
        expect.set_options(timeout=TIMEOUT)
        self.problems = []
        self.expected_status = set()
        self.page.on("pageerror", lambda e: self.problems.append(f"script error: {e}"))
        self.page.on("console", self._console)
        self.page.on("response", self._response)

    def _console(self, message):
        if message.type != "error":
            return
        # Browsers log every 4xx answer, and tests provoke those on purpose.
        if "Failed to load resource" in message.text and "status of 4" in message.text:
            return
        self.problems.append(f"console error: {message.text}")

    def _response(self, response):
        if response.status >= 500 and response.status not in self.expected_status:
            self.problems.append(f"{response.status} on {response.url}")

    def login(self):
        self.page.goto(BASE)
        self.page.locator('input[type="password"]').fill(KEY)
        self.page.locator('input[type="password"]').press("Enter")
        expect(self.page.get_by_role("heading", name="Dashboard")).to_be_visible()

    def open_tenant(self, name, tab="overview"):
        self.page.goto(f"{BASE}/tenants/{name}?tab={tab}")
        expect(self.page.get_by_role("heading", name=name)).to_be_visible()

    def click(self, label):
        self.page.get_by_role("button", name=label, exact=True).first.click()

    def answer(self, label):
        """Presses a button in the confirmation dialog."""
        self.page.get_by_role("dialog").get_by_role("button", name=label, exact=True).click()
        expect(self.page.get_by_role("dialog")).to_have_count(0)

    def message(self, text, timeout=SLOW):
        expect(self.page.get_by_text(text).first).to_be_visible(timeout=timeout)

    def status(self, value):
        expect(self.page.locator(".status-badge").first).to_have_text(
            re.compile(value, re.I), timeout=SLOW)

    def clipboard(self):
        return self.page.evaluate("navigator.clipboard.readText()")


@pytest.fixture(scope="module")
def browser():
    with sync_playwright() as driver:
        instance = driver.chromium.launch(args=["--no-sandbox"])
        yield instance
        instance.close()


@pytest.fixture
def ui(browser):
    session = Ui(browser)
    yield session
    session.context.close()
    assert not session.problems, session.problems


def new_name():
    return "u" + uuid.uuid4().hex[:10]


# --- Login -------------------------------------------------------------------

def test_login_keeps_session_and_logout_ends_it(ui):
    ui.page.goto(BASE)
    field = ui.page.locator('input[type="password"]')
    ui.page.locator('button[type="submit"]').click()
    expect(ui.page.get_by_text("Please enter an API key")).to_be_visible()

    field.fill("wrong-key")
    field.press("Enter")
    expect(ui.page.get_by_text("Invalid API key")).to_be_visible()

    ui.login()
    ui.page.reload()
    expect(ui.page.get_by_role("heading", name="Dashboard")).to_be_visible()

    ui.click("Logout")
    expect(ui.page.locator('input[type="password"]')).to_be_visible()
    ui.page.reload()
    expect(ui.page.locator('input[type="password"]')).to_be_visible()


def test_revoked_key_returns_to_login_with_a_reason(ui):
    ui.login()
    ui.page.route("**/api/v1/**", lambda route: route.fulfill(
        status=401, json={"detail": "Invalid API key"}))
    ui.page.get_by_role("link", name="Health", exact=True).click()
    expect(ui.page.locator('input[type="password"]')).to_be_visible()
    expect(ui.page.get_by_text("Invalid or expired API key").first).to_be_visible()


# --- Navigation --------------------------------------------------------------

def test_every_page_opens_from_the_menu_and_by_direct_link(ui, tenant):
    name = tenant("plain-only")
    ui.login()
    page = ui.page
    page.get_by_role("link", name="Tenants", exact=True).click()
    expect(page.get_by_role("heading", name="Tenants")).to_be_visible()
    expect(page.get_by_text(re.compile(r"\d+ tenant\(s\) total"))).to_be_visible()

    page.get_by_role("link", name="Health", exact=True).click()
    expect(page.get_by_role("heading", name="System Health")).to_be_visible()

    page.get_by_role("link", name="Dashboard", exact=True).click()
    expect(page.get_by_role("heading", name="Dashboard")).to_be_visible()

    page.get_by_role("link", name="New Tenant").first.click()
    expect(page).to_have_url(f"{BASE}/tenants/new")

    for path, heading in [("/tenants", "Tenants"), ("/health", "System Health"),
                          (f"/tenants/{name}", name)]:
        page.goto(BASE + path)
        expect(page.get_by_role("heading", name=heading)).to_be_visible()

    page.goto(f"{BASE}/no-such-page")
    expect(page.get_by_role("heading", name="Dashboard")).to_be_visible()

    page.goto(f"{BASE}/tenants/{name}")
    page.get_by_text("Back to Tenants").click()
    expect(page.get_by_role("heading", name="Tenants")).to_be_visible()


def test_unknown_tenant_shows_a_message_not_a_blank_page(ui):
    ui.login()
    ui.page.goto(f"{BASE}/tenants/does-not-exist")
    expect(ui.page.get_by_text("Back to Tenants")).to_be_visible()
    expect(ui.page.get_by_role("alert")).to_contain_text("does-not-exist")


def test_dashboard_and_health_show_real_numbers(ui, tenant):
    name = tenant("plain-only")
    expected = str(len([d for d in TENANTS.iterdir() if d.is_dir()]))
    ui.login()
    page = ui.page
    page.wait_for_timeout(9000)  # past the status cache
    page.reload()
    expect(page.get_by_text(expected, exact=True).first).to_be_visible()

    page.goto(f"{BASE}/health")
    expect(page.get_by_text("Overall Status")).to_be_visible()
    expect(page.get_by_text("Total Memory Used")).to_be_visible()
    row = page.locator("dl > div", has_text="Total Memory Used")
    expect(row).to_contain_text(re.compile(r"\d.*(KB|MB|GB)"))
    ui.click("Refresh")
    expect(page.get_by_text("Overall Status")).to_be_visible()
    assert name


# --- Create ------------------------------------------------------------------

@pytest.mark.parametrize("mode,persistence", [
    ("tls-only", "memory-only"), ("dual-mode", "persistent"), ("plain-only", "memory-only")])
def test_create_tenant_with_the_form(ui, mode, persistence):
    name = new_name()
    ui.login()
    try:
        ui.page.goto(f"{BASE}/tenants/new")
        ui.page.locator("#tenant_name").fill(name)
        ui.page.locator("#maxmemory_mb").fill("64")
        ui.page.locator("#docker_limit_mb").fill("128")
        ui.page.locator("#security_mode").select_option(mode)
        ui.page.locator("#persistence_mode").select_option(persistence)
        ui.click("Create Tenant")
        expect(ui.page).to_have_url(f"{BASE}/tenants/{name}?tab=connection", timeout=SLOW)
        expect(ui.page.get_by_role("heading", name=name)).to_be_visible()
        cfg = config(name)
        assert (cfg["SECURITY_MODE"], cfg["PERSISTENCE_MODE"]) == (mode, persistence)
    finally:
        cli("rm", name, "--force", check=False)


@pytest.mark.parametrize("bad", ["ab", "1abc", "abc-", "a--b"])
def test_form_explains_a_bad_tenant_name(ui, bad):
    ui.login()
    ui.page.goto(f"{BASE}/tenants/new")
    ui.page.locator("#tenant_name").fill(bad)
    ui.click("Create Tenant")
    expect(ui.page.get_by_text(re.compile(r"3-63 characters|single hyphens"))).to_be_visible()
    expect(ui.page).to_have_url(f"{BASE}/tenants/new")
    assert not (TENANTS / bad).exists()


def test_form_explains_a_duplicate_tenant(ui, tenant):
    name = tenant("plain-only")
    ui.login()
    ui.page.goto(f"{BASE}/tenants/new")
    ui.page.locator("#tenant_name").fill(name)
    ui.page.locator("#maxmemory_mb").fill("64")
    ui.page.locator("#docker_limit_mb").fill("128")
    ui.click("Create Tenant")
    message = ui.page.get_by_text("already exists").first
    expect(message).to_be_visible(timeout=SLOW)
    assert "\x1b" not in message.inner_text() and "[0;" not in message.inner_text()


def test_form_explains_memory_limits(ui):
    ui.login()
    ui.page.goto(f"{BASE}/tenants/new")
    ui.page.locator("#tenant_name").fill(new_name())
    ui.page.locator("#maxmemory_mb").fill("512")
    ui.page.locator("#docker_limit_mb").fill("512")
    ui.click("Create Tenant")
    expect(ui.page.get_by_text("Must be at least 1.5x max memory")).to_be_visible()


def test_form_lowercases_the_name_while_typing(ui):
    ui.login()
    ui.page.goto(f"{BASE}/tenants/new")
    ui.page.locator("#tenant_name").fill("ShopOne")
    expect(ui.page.locator("#tenant_name")).to_have_value("shopone")


# --- Tenant actions ----------------------------------------------------------

def test_stop_start_restart_buttons(ui, tenant):
    name = tenant("plain-only", "persistent")
    fill(name)
    ui.login()
    ui.open_tenant(name)
    ui.status("running")

    ui.click("Stop")
    ui.answer("Cancel")
    assert health_of(name) == "healthy"
    ui.click("Stop")
    ui.answer("Stop tenant")
    ui.message("Tenant stopped successfully")
    ui.status("stopped")
    assert health_of(name) == ""

    ui.click("Start")
    ui.message("Tenant started successfully")
    ui.status("running")
    wait_healthy(name)
    assert stored(name) == 500

    ui.click("Restart")
    ui.answer("Restart tenant")
    ui.message("Tenant restarted successfully")
    wait_healthy(name)
    assert stored(name) == 500


def health_of(name):
    from conftest import health
    return health(name)


def test_detail_page_shows_the_real_connection_values(ui, tenant):
    name = tenant("dual-mode")
    cfg = config(name)
    ui.login()
    ui.open_tenant(name)
    body = ui.page.locator("body")
    expect(body).to_contain_text(cfg["PORT_TLS"])
    expect(body).to_contain_text(cfg["PORT_PLAIN"])
    expect(body).to_contain_text("Memory")
    expect(body).to_contain_text("Hit rate")
    expect(body).not_to_contain_text("NaN")
    expect(body).not_to_contain_text("undefined")


@pytest.mark.parametrize("target", ["dual-mode", "plain-only"])
def test_change_security_mode(ui, tenant, target):
    name = tenant("tls-only")
    fill(name)
    ui.login()
    ui.open_tenant(name, "settings")
    select = ui.page.locator("#change-security-mode")

    select.select_option(target)
    ui.click("Change security")
    ui.answer("Cancel")
    assert config(name)["SECURITY_MODE"] == "tls-only"

    ui.click("Change security")
    ui.answer("Change and restart")
    ui.message(f"Security mode changed to {target}")
    expect(select).to_have_value(target, timeout=SLOW)
    wait_healthy(name)
    assert config(name)["SECURITY_MODE"] == target
    assert stored(name) == 500


def test_change_memory_limits(ui, tenant):
    name = tenant("plain-only")
    fill(name)
    ui.login()
    ui.open_tenant(name, "settings")
    ui.page.locator("#maxmemory_mb").fill("96")
    expect(ui.page.locator("#docker_limit_mb")).to_have_value("192")
    ui.click("Save limits")
    ui.answer("Change and restart")
    ui.message("Memory limits changed")
    wait_healthy(name)
    assert (config(name)["MAXMEMORY"], config(name)["DOCKER_LIMIT"]) == ("96", "192")
    assert stored(name) == 500


def test_create_new_password(ui, tenant):
    name = tenant("plain-only")
    old = config(name)["PASSWORD"]
    ui.login()
    ui.open_tenant(name, "settings")
    ui.click("Create new password")
    ui.answer("Create new password")
    ui.message("Password changed")
    new = config(name)["PASSWORD"]
    assert new != old
    expect(ui.page.get_by_text(new)).to_be_visible()


def test_delete_needs_the_tenant_name(ui, tenant):
    name = tenant("plain-only")
    ui.login()
    ui.open_tenant(name, "settings")
    ui.click("Delete")
    confirm = ui.page.get_by_role("dialog").get_by_role("button", name="Delete tenant")
    ui.page.locator("#confirm-text").fill(name[:-1])
    expect(confirm).to_be_disabled()
    ui.answer("Cancel")
    assert (TENANTS / name).exists()

    ui.click("Delete")
    ui.page.locator("#confirm-text").fill(name)
    confirm.click()
    expect(ui.page).to_have_url(f"{BASE}/tenants", timeout=SLOW)
    expect(ui.page.get_by_role("link", name=name, exact=True)).to_have_count(0)
    assert not (TENANTS / name).exists()


# --- Backups -----------------------------------------------------------------

def test_backup_restore_and_delete_buttons(ui, tenant):
    name = tenant("plain-only")
    fill(name)
    ui.login()
    ui.open_tenant(name, "backups")
    ui.click("Create Backup")
    ui.message("Backup created successfully")
    rows = ui.page.locator("tbody tr")
    expect(rows).to_have_count(1)

    rcli(name, "FLUSHALL")
    ui.click("Restore")
    ui.answer("Cancel")
    assert stored(name) == 0

    ui.click("Restore")
    ui.answer("Restore backup")
    ui.message("Backup restored successfully")
    wait_healthy(name)
    assert stored(name) == 500
    ui.status("running")

    ui.click("Delete")
    ui.answer("Cancel")
    assert api("GET", f"/system/backups/{name}").json()["data"]["backups"]

    ui.click("Delete")
    ui.answer("Delete backup")
    ui.message("Backup deleted successfully")
    expect(rows).to_have_count(0)
    assert not api("GET", f"/system/backups/{name}").json()["data"]["backups"]


# --- RedisInsight and handover -----------------------------------------------

def test_redisinsight_panel(ui, tenant):
    name = tenant("plain-only")
    ui.login()
    ui.open_tenant(name, "insight")
    ui.click("Enable RedisInsight")
    ui.message("RedisInsight enabled successfully")
    expect(ui.page.get_by_text("Access RedisInsight")).to_be_visible(timeout=SLOW)
    wait_healthy(name)

    ui.page.reload()
    ui.status("running")
    password = config(name)["INSIGHT_PASS"]
    expect(ui.page.get_by_role("button", name="Show login")).to_be_visible()
    expect(ui.page.get_by_text(password)).to_have_count(0)
    ui.click("Show login")
    expect(ui.page.get_by_text(password)).to_be_visible()

    ui.click("Disable")
    ui.answer("Disable RedisInsight")
    ui.message("RedisInsight disabled")
    expect(ui.page.get_by_role("button", name="Enable RedisInsight")).to_be_visible(timeout=SLOW)
    wait_healthy(name)


@pytest.mark.parametrize("mode", ["tls-only", "dual-mode", "plain-only"])
def test_handover_panel_shows_and_copies_real_credentials(ui, tenant, mode):
    name = tenant(mode)
    password = config(name)["PASSWORD"]
    ui.login()
    ui.open_tenant(name, "connection")
    ui.page.get_by_role("button", name="Show Credentials").click()
    ui.page.get_by_role("button", name="Copy Credentials").click()
    ui.message("Credentials copied to clipboard", timeout=TIMEOUT)
    assert password in ui.clipboard()

    if mode != "plain-only":
        ui.page.get_by_role("button", name="Copy TLS WordPress Config").click()
        assert password in ui.clipboard() and config(name)["PORT_TLS"] in ui.clipboard()
    if mode != "tls-only":
        ui.page.get_by_role("button", name=re.compile("Copy Plain")).first.click()
        assert password in ui.clipboard() and config(name)["PORT_PLAIN"] in ui.clipboard()

    ui.click("Regenerate Handover Package")
    ui.message("Handover package regenerated")
    ui.page.get_by_role("button", name="Hide Credentials").click()
    expect(ui.page.get_by_role("button", name="Copy Credentials")).to_have_count(0)
