"""Chromium smoke tests for the published /fuellens/ preview.

The preview must use --demo with FUELLENS_SUPABASE_URL=https://mock.supabase.co
and FUELLENS_SUPABASE_PUBLISHABLE_KEY=sb_publishable_browser_test.
The simulated service never contacts a live Supabase project.
"""
import argparse
import base64
import json
import re
from pathlib import Path
from urllib.parse import urlsplit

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
        page.get_by_role("link", name="Dashboard", exact=True).click()
        page.get_by_role("link", name="Oil Changes", exact=True).click()
        expect(page.get_by_role("heading", name="Oil Changes", exact=True)).to_be_visible()
        page.get_by_label("Upload speedometer photo").set_input_files(digital_photo(page, "50348", False, False))
        page.get_by_role("button", name="Read odometer").click()
        expect(page.get_by_label("Observed odometer (km)")).to_have_value("50348", timeout=70_000)
        expect(page.get_by_label("Oil change at (km)")).to_have_value("")
        page.get_by_label("Oil change at (km)").fill("50000")
        page.get_by_text("I checked the observed reading").click()
        page.get_by_role("button", name="Save oil change").click()
        expect(page.get_by_text("50,000 km", exact=True)).to_be_visible()
        expect(page.get_by_text("Observed odometer 50,348 km", exact=True)).to_be_visible()
        assert_no_overflow(page)
    assert not warnings, warnings
    context.close()


def mocked_account(browser, approved):
    context = browser.new_context()
    page = context.new_page()
    seen = {"registered": False, "saved": {}, "service": {}, "refresh": 0}
    profile = {"id": owner, "full_name": "driver_one", "username": "driver_one"}
    credentials = {"email": "driver_one@users.fuellens.invalid", "password": "abc123"}
    session = {"user": {"id": owner}, "access_token": "test-access", "refresh_token": "test-refresh", "expires_in": 3600}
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
        if path.path.endswith("/signup"):
            info = route.request.post_data_json
            assert info["email"] == credentials["email"]
            if info["password"] == "abc":
                status, value = 422, {"error_code": "weak_password", "msg": "Password should be at least 6 characters."}
            else:
                assert info == credentials
                seen["registered"] = True
                value = session
        elif path.path.endswith("/token"):
            info = route.request.post_data_json
            if path.query.endswith("password"):
                assert info["email"] == credentials["email"]
                if info["password"] == credentials["password"]:
                    value = session
                else:
                    status, value = 400, {"error_code": "invalid_credentials"}
            else:
                assert info["refresh_token"] == "test-refresh"
                seen["refresh"] += 1
                value = session
        elif path.path.endswith("/access_profile"):
            value = profile if approved else None
        elif path.path.endswith("/read_snapshot"):
            value = {"vehicles": [current_vehicle], "settings": {"default_vehicle_id": vehicle},
                     "odometer_logs": [item["p_log"] for item in seen["saved"].values()], "fuel_entries": [],
                     "oil_changes": list(seen["service"].values())}
        elif path.path.endswith("/save_entry"):
            payload = route.request.post_data_json
            seen["saved"][payload["p_operation"]] = payload
            value = None
        elif path.path.endswith("/save_oil_change"):
            item = route.request.post_data_json["p_oil_change"]
            assert item["vehicle_id"] == vehicle
            item["updated_at"] = "2026-12-08T00:00:00Z"
            seen["service"][item["id"]] = item
            value = None
        elif path.path.endswith("/delete_oil_change"):
            payload = route.request.post_data_json
            del seen["service"][payload["p_id"]]
            value = None
        elif path.path.endswith("/logout"):
            value = None
        else:
            raise AssertionError(f"Unexpected mocked API route {path.path}")
        route.fulfill(status=status, headers=headers, content_type="application/json", body=json.dumps(value))

    context.route("https://mock.supabase.co/**", supabase)
    page.goto(args.url + ("login/" if not approved else ""))
    if not approved:
        expect(page.get_by_role("button", name="Sign in", exact=True)).to_be_visible(timeout=30_000)
        page.get_by_role("link", name="New to FuelLens? Create an account").click()
        expect(page.get_by_role("heading", name="Create your account")).to_be_visible()
        page.get_by_role("link", name="Already registered? Sign in").click()
        expect(page.get_by_role("button", name="Sign in", exact=True)).to_be_visible()
        page.get_by_role("link", name="New to FuelLens? Create an account").click()
        expect(page.get_by_role("heading", name="Create your account")).to_be_visible()
        page.get_by_label("Username", exact=True).fill("Driver_One")
        page.get_by_label("Password", exact=True).fill("abc")
        page.get_by_role("button", name="Create account", exact=True).click()
        expect(page.get_by_role("alert")).to_have_text("Password should be at least 6 characters.")
        page.get_by_label("Password", exact=True).fill(credentials["password"])
        page.get_by_role("button", name="Create account", exact=True).click()
        expect(page.get_by_role("heading", name="Account approval required")).to_be_visible(timeout=30_000)
        assert "access-denied" in page.url and seen["registered"]
        context.close()
        return

    page.get_by_label("Username", exact=True).fill("Driver_One", timeout=30_000)
    page.get_by_label("Password", exact=True).fill("wrong-password")
    page.get_by_role("button", name="Sign in", exact=True).click()
    expect(page.get_by_text("Check your username and password and try again.")).to_be_visible()
    page.get_by_label("Password", exact=True).fill(credentials["password"])
    page.get_by_role("button", name="Sign in", exact=True).click()
    expect(page.get_by_role("heading", name="Hello, driver_one")).to_be_visible(timeout=30_000)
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
    page.get_by_role("link", name="Dashboard", exact=True).click()
    page.get_by_role("link", name="Oil Changes", exact=True).click()
    page.get_by_label("Oil change at (km)").fill("1040")
    page.get_by_label("Observed odometer (km)").fill("1060")
    page.get_by_role("button", name="Save oil change").click()
    expect(page.get_by_text("1,040 km", exact=True)).to_be_visible()
    page.reload()
    expect(page.get_by_text("Observed odometer 1,060 km", exact=True)).to_be_visible(timeout=30_000)
    page.get_by_role("button", name="Edit oil change").click()
    page.get_by_label("Oil change at (km)").fill("1045")
    page.get_by_role("button", name="Save oil change").click()
    expect(page.get_by_text("1,045 km", exact=True)).to_be_visible()
    page.get_by_role("button", name="Delete oil change").click()
    page.get_by_role("dialog").get_by_role("button", name="Delete oil change").click()
    expect(page.get_by_role("heading", name="No oil changes recorded")).to_be_visible()
    assert not seen["service"]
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
print("Passed desktop, Android- and iPhone-sized Chromium, local OCR, username registration and sign-in, approval, oil changes, offline reload, and synchronization.")
