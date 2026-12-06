"""Chromium smoke tests for the published /fuellens/ preview.

The preview must use --demo with FUELLENS_SUPABASE_URL=https://mock.supabase.co
and FUELLENS_SUPABASE_PUBLISHABLE_KEY=sb_publishable_browser_test.
The simulated service never contacts Google or a Supabase project.
"""
import argparse
import base64
import hashlib
import json
import re
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

from playwright.sync_api import expect, sync_playwright

parser = argparse.ArgumentParser()
parser.add_argument("--url", default="http://127.0.0.1:4173/fuellens/")
parser.add_argument("--chrome", help="Path to a local Chromium or Chrome executable")
parser.add_argument("--screenshots", type=Path)
args = parser.parse_args()
owner = "00000000-0000-0000-0000-000000000001"
vehicle = "00000000-0000-0000-0000-000000000101"


def assert_no_overflow(page):
    assert page.evaluate("document.documentElement.scrollWidth <= window.innerWidth"), page.url
    expect(page.locator("#blazor-error-ui")).to_be_hidden()


def digital_photo(page, digits, dark, blur):
    data = page.evaluate("""([digits, dark, blur]) => {
        const canvas = document.createElement('canvas');
        canvas.width = 850; canvas.height = 250;
        const ctx = canvas.getContext('2d');
        ctx.fillStyle = dark ? '#131813' : '#1e2422';
        ctx.fillRect(0, 0, canvas.width, canvas.height);
        ctx.fillStyle = dark ? '#758475' : '#ebf9d9';
        ctx.filter = blur ? 'blur(1.5px)' : 'none';
        ctx.font = 'bold 94px monospace';
        ctx.fillText('ODO ' + digits, 30, 150);
        ctx.font = 'bold 40px monospace';
        ctx.fillText('KM', 580, 150);
        return canvas.toDataURL('image/png').split(',')[1];
    }""", [digits, dark, blur])
    return {"name": "odometer.png", "mimeType": "image/png", "buffer": base64.b64decode(data)}


def install_ready(page):
    manifest = page.evaluate("fetch(document.querySelector('link[rel=manifest]').href).then(r => r.json())")
    assert manifest["scope"] == "./" and manifest["display"] == "standalone"
    assert any(icon["purpose"] == "maskable" for icon in manifest["icons"])
    page.wait_for_function("navigator.serviceWorker.controller !== null", timeout=45_000)
    assert page.evaluate("navigator.serviceWorker.controller.scriptURL.endsWith('/fuellens/service-worker.js')")


def demo_layout(browser, device, name, ocr=False):
    context = browser.new_context(**device)
    page = context.new_page()
    warnings = []
    page.on("pageerror", lambda error: warnings.append(str(error)))
    page.on("console", lambda message: print(f"{name}: {message.text[:1600]}", flush=True) if message.type == "error" else None)
    page.on("response", lambda response: print(f"{name}: {response.status} {response.url}", flush=True) if response.status >= 400 else None)
    page.goto(args.url)
    expect(page.get_by_role("heading", name=re.compile(r"Track every drop[.]\s*Know every kilometre[.]"))).to_be_visible(timeout=30_000)
    assert_no_overflow(page)
    page.get_by_role("button", name="Explore sample data").click()
    expect(page.get_by_role("heading", name="Hello, Demo")).to_be_visible()
    expect(page.get_by_text("Vehicle trends")).to_be_visible()
    page.wait_for_function("window.Chart?.getChart(document.querySelector('canvas')) != null")
    page.get_by_role("button", name="Daily", exact=True).click()
    page.get_by_role("button", name="Monthly", exact=True).click()
    install_ready(page)
    assert_no_overflow(page)
    if args.screenshots:
        args.screenshots.mkdir(parents=True, exist_ok=True)
        page.screenshot(path=args.screenshots / f"{name}.png", full_page=True)
    page.get_by_role("link", name="History", exact=True).click()
    expect(page.get_by_role("heading", name="History")).to_be_visible()
    assert_no_overflow(page)
    page.get_by_role("link", name="Vehicles", exact=True).click()
    expect(page.get_by_text("City Cruiser")).to_be_visible()
    page.get_by_role("link", name="Settings", exact=True).click()
    page.get_by_label("Appearance").select_option("Dark")
    page.get_by_role("button", name="Save preferences").click()
    expect(page.locator("html")).to_have_attribute("data-theme", "dark")
    assert_no_overflow(page)
    if ocr:
        page.get_by_role("link", name="Add Entry", exact=True).click()
        expect(page.get_by_role("heading", name="Add fuel")).to_be_visible()
        page.get_by_label("Fuel price (₹/L)").fill("100.00")
        page.get_by_label("Amount paid (₹)").fill("1500.00")
        page.get_by_label("Odometer reading (km)").focus()
        expect(page.get_by_label("Fuel quantity (L)")).not_to_have_value("")
        assert float(page.get_by_label("Fuel quantity (L)").input_value()) == 15
        assert_no_overflow(page)
        page.goto(args.url + "odometer/")
        expect(page.get_by_role("heading", name="Log odometer")).to_be_visible(timeout=30_000)
        page.locator("input[type=datetime-local]").fill("2029-12-08T14:34:00")
        for digits, dark, blur in (("50123", False, False), ("50238", True, False), ("50347", True, True)):
            page.get_by_label("Upload odometer photo").set_input_files(digital_photo(page, digits, dark, blur))
            page.get_by_role("button", name="Read odometer").click()
            expect(page.get_by_label("Odometer reading (km)")).to_have_value(digits, timeout=70_000)
            expect(page.get_by_text("I’ve checked the odometer reading")).to_be_visible()
        page.get_by_label("Odometer reading (km)").fill("50348")
        page.get_by_text("I’ve checked the odometer reading").click()
        page.get_by_role("button", name="Save entry").click()
        expect(page.get_by_role("heading", name="History")).to_be_visible(timeout=30_000)
        expect(page.get_by_text("50,348.00 km", exact=True)).to_be_visible()
    assert not warnings, warnings
    context.close()


def mocked_account(browser, approved):
    context = browser.new_context()
    page = context.new_page()
    seen = {"code": None, "saved": {}, "refresh": 0}
    profile = {"id": owner, "full_name": "Test Driver", "email": "example@gmail.com", "avatar_url": None}
    current_vehicle = {"id": vehicle, "vehicle_name": "Test car", "vehicle_type": "Car", "manufacturer": "Honda",
                       "model": "City", "fuel_type": "Petrol", "initial_odometer": 1000, "is_active": True, "is_default": True}

    def supabase(route):
        headers = {"access-control-allow-origin": "*", "access-control-allow-headers": "*",
                   "access-control-allow-methods": "GET,POST,OPTIONS"}
        path = urlsplit(route.request.url)
        if route.request.method == "OPTIONS":
            route.fulfill(status=204, headers=headers)
            return
        status = 200
        if path.path.endswith("/authorize"):
            query = parse_qs(path.query)
            assert query["provider"] == ["google"]
            assert query["code_challenge_method"] == ["s256"]
            seen["code"] = query["code_challenge"][0]
            route.fulfill(status=302, headers={**headers, "location": query["redirect_to"][0] + "?code=browser-test"})
            return
        if path.path.endswith("/token"):
            info = route.request.post_data_json
            if path.query.endswith("pkce"):
                assert info["auth_code"] == "browser-test"
                check = base64.urlsafe_b64encode(hashlib.sha256(info["code_verifier"].encode()).digest()).decode().rstrip("=")
                assert check == seen["code"]
            else:
                assert info["refresh_token"] == "test-refresh"
                seen["refresh"] += 1
            value = {"user": {"id": owner}, "access_token": "test-access", "refresh_token": "test-refresh", "expires_in": 3600}
        elif path.path.endswith("/access_profile"):
            value = profile if approved else None
        elif path.path.endswith("/read_snapshot"):
            value = {"vehicles": [current_vehicle], "settings": {"default_vehicle_id": vehicle},
                     "odometer_logs": [item["p_log"] for item in seen["saved"].values()], "fuel_entries": []}
        elif path.path.endswith("/save_entry"):
            payload = route.request.post_data_json
            seen["saved"][payload["p_operation"]] = payload
            value = None
        elif path.path.endswith("/logout"):
            value = None
        else:
            raise AssertionError(f"Unexpected mocked API route {path.path}")
        route.fulfill(status=status, headers=headers, content_type="application/json", body=json.dumps(value))

    context.route("https://mock.supabase.co/**", supabase)
    page.goto(args.url)
    page.get_by_role("button", name="Continue with Google").click(timeout=30_000)
    if not approved:
        expect(page.get_by_role("heading", name="Access limited")).to_be_visible(timeout=30_000)
        assert "access-denied" in page.url
        context.close()
        return

    expect(page.get_by_role("heading", name="Hello, Test")).to_be_visible(timeout=30_000)
    install_ready(page)
    expect(page.get_by_text("Test car", exact=True).last).to_be_visible()
    page.get_by_role("link", name="Log Odometer", exact=True).click()
    context.set_offline(True)
    expect(page.get_by_text("Offline", exact=True)).to_be_visible()
    page.get_by_label("Odometer reading (km)").fill("1060")
    page.get_by_role("button", name="Save entry").click()
    expect(page.get_by_role("heading", name="History")).to_be_visible()
    expect(page.get_by_role("heading", name="1 pending entry")).to_be_visible()
    assert not seen["saved"]
    page.reload()
    expect(page.get_by_role("heading", name="1 pending entry")).to_be_visible(timeout=30_000)
    page.evaluate("""() => {
        const saved = JSON.parse(localStorage.getItem('fuellens.session'));
        saved.expires = 0;
        localStorage.setItem('fuellens.session', JSON.stringify(saved));
    }""")
    context.set_offline(False)
    expect(page.get_by_role("heading", name="1 pending entry")).to_have_count(0, timeout=30_000)
    expect(page.get_by_text("1,060.00 km", exact=True)).to_be_visible()
    assert len(seen["saved"]) == 1
    assert seen["refresh"] >= 1
    page.get_by_role("link", name="Settings", exact=True).click()
    page.get_by_role("button", name="Sign out", exact=True).click()
    page.get_by_role("dialog").get_by_role("button", name="Sign out", exact=True).click()
    expect(page.get_by_role("heading", name=re.compile(r"Track every drop[.]\s*Know every kilometre[.]"))).to_be_visible()
    assert page.evaluate("fuel.cache.get('active-user')") is None
    assert page.evaluate("localStorage.getItem('fuellens.session')") is None
    context.close()


with sync_playwright() as playwright:
    browser = playwright.chromium.launch(headless=True, executable_path=args.chrome, args=["--disable-dev-shm-usage"])
    demo_layout(browser, {"viewport": {"width": 1440, "height": 1000}}, "desktop")
    demo_layout(browser, playwright.devices["Pixel 7"], "android-sized", ocr=True)
    demo_layout(browser, playwright.devices["iPhone SE"], "iphone-sized")
    mocked_account(browser, approved=False)
    mocked_account(browser, approved=True)
    browser.close()
print("Passed desktop, Android- and iPhone-sized Chromium, local OCR, PKCE simulation, access denial, offline reload, and synchronization.")
