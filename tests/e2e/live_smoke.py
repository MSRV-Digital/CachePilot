"""Read-only browser check of a running site. It opens pages and never clicks
anything that changes data, so it is safe on production.

Usage: BASE=https://host E2E_API_KEY=... python live_smoke.py
"""
import os
import re
import sys

from playwright.sync_api import expect, sync_playwright

BASE = os.environ["BASE"].rstrip("/")
KEY = os.environ["E2E_API_KEY"]


def main():
    problems = []
    with sync_playwright() as driver:
        browser = driver.chromium.launch(args=["--no-sandbox"])
        page = browser.new_context(ignore_https_errors=True).new_page()
        page.set_default_timeout(20_000)
        expect.set_options(timeout=20_000)
        page.on("pageerror", lambda e: problems.append(f"script error: {e}"))
        page.on("console", lambda m: m.type == "error" and "status of 4" not in m.text
                and problems.append(f"console: {m.text}"))
        page.on("response", lambda r: r.status >= 500 and problems.append(f"{r.status} {r.url}"))

        page.goto(BASE)
        field = page.locator('input[type="password"]')
        field.fill("wrong-key")
        field.press("Enter")
        page.get_by_text("Invalid API key").wait_for()
        field.fill(KEY)
        field.press("Enter")
        page.get_by_role("heading", name="Dashboard").wait_for()
        print("ok  login refuses wrong key, accepts right key")

        page.get_by_role("link", name="Health", exact=True).click()
        page.get_by_text("Overall Status").wait_for()
        expect(page.locator("tr", has_text="Total Memory Used")).to_contain_text(re.compile(r"MB|GB"))
        print("ok  health page")

        page.get_by_role("link", name="Tenants", exact=True).click()
        page.get_by_text(re.compile(r"\d+ tenant\(s\) total")).wait_for()
        names = [a.inner_text() for a in page.locator("tbody td a.font-semibold").all()]
        print(f"ok  tenant list: {len(names)} tenants")

        for name in names:
            page.goto(f"{BASE}/tenants/{name}")
            page.get_by_role("heading", name=name).wait_for()
            page.get_by_text("Performance Statistics").wait_for()
            status = page.locator(".status-badge").first.inner_text()
            body = page.locator("body").inner_text()
            for word in ("NaN", "undefined", "[object"):
                if word in body:
                    problems.append(f"{name}: page shows {word}")
            print(f"ok  {name}: {status}")

        page.get_by_role("button", name="Logout").click()
        field.wait_for()
        print("ok  logout")
        browser.close()

    for problem in problems:
        print("PROBLEM", problem)
    sys.exit(1 if problems else 0)


main()
