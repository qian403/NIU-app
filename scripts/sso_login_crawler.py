#!/usr/bin/env python3
import argparse
import json
import os
import shutil
import socket
import subprocess
import tempfile
import time
from playwright.sync_api import sync_playwright

UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
LOGIN_URL = "https://ccsys1.niu.edu.tw/SSO/login"
ORIGIN = "https://ccsys1.niu.edu.tw"
REFERER = "https://ccsys1.niu.edu.tw/SSO/"
ACCEPT = "application/json, text/plain, */*"
CHROME_PATH = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"


def headers(cookie=None, bearer=None, content_type=False):
    result = {
        "User-Agent": UA,
        "Accept": ACCEPT,
        "Accept-Language": "zh-TW,zh;q=0.9,en;q=0.8",
        "Origin": ORIGIN,
        "Referer": REFERER,
        "Sec-Fetch-Dest": "empty",
        "Sec-Fetch-Mode": "cors",
        "Sec-Fetch-Site": "same-origin",
    }
    if cookie:
        result["Cookie"] = "niu_sso_at=" + cookie
    if bearer:
        result["Authorization"] = "Bearer " + bearer
    if content_type:
        result["Content-Type"] = "application/json"
    return result


def call(page, url, request_headers, method="GET", body=None):
    script = """
    async ({url, headers, method, body}) => {
        const init = { method, headers, credentials: 'include' };
        if (body !== null) init.body = body;
        const response = await fetch(url, init);
        return { status: response.status, text: await response.text() };
    }
    """
    return page.evaluate(script, {"url": url, "headers": request_headers, "method": method, "body": body})


def wait_cookie(context, timeout):
    deadline = time.time() + timeout
    while time.time() < deadline:
        for cookie in context.cookies():
            if cookie["name"] == "niu_sso_at":
                return cookie["value"]
        time.sleep(0.5)
    return None


def port_from_url(url):
    return int(url.rsplit(":", 1)[1].rstrip("/"))


def wait_port(port, timeout):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=1):
                return True
        except OSError:
            time.sleep(0.5)
    return False


def launch_chrome(chrome_path, port, user_data_dir):
    process = subprocess.Popen(
        [
            chrome_path,
            "--remote-debugging-port=" + str(port),
            "--user-data-dir=" + user_data_dir,
            "--no-first-run",
            "--no-default-browser-check",
            "--disable-background-networking",
        ],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    if not wait_port(port, 30):
        process.terminate()
        raise RuntimeError("Chrome remote debugging port did not open")
    return process


def login(page, account, password, timeout):
    page.goto(LOGIN_URL, wait_until="domcontentloaded", timeout=30000)
    page.wait_for_selector("#username", timeout=30000)
    page.fill("#username", account)
    page.fill("#password", password)
    submit = page.locator('form.login-form button[type="submit"]')
    deadline = time.time() + timeout
    last_click = 0
    while time.time() < deadline:
        if submit.is_enabled():
            break
        if time.time() - last_click >= 8:
            box = page.locator(".turnstile-widget").bounding_box()
            if box:
                page.mouse.click(box["x"] + 35, box["y"] + box["height"] / 2)
                last_click = time.time()
        page.wait_for_timeout(1000)
    if not submit.is_enabled():
        raise RuntimeError("Turnstile did not enable the login button")
    submit.click()
    return wait_cookie(page.context, timeout)


def json_summary(text):
    try:
        payload = json.loads(text)
    except Exception:
        return {"json": False}
    result = {"json": True}
    if isinstance(payload, dict):
        if "success" in payload:
            result["success"] = payload["success"]
        if "message" in payload:
            result["message"] = payload["message"]
        data = payload.get("data")
        if isinstance(data, dict):
            result["acnt"] = data.get("acnt")
            result["exp"] = bool(data.get("exp"))
        if "guid" in payload:
            result["guid_present"] = bool(payload.get("guid"))
        if "token" in payload:
            result["token_present"] = bool(payload.get("token"))
            result["exp"] = bool(payload.get("exp"))
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--account")
    parser.add_argument("--password")
    parser.add_argument("--cookie")
    parser.add_argument("--timeout", type=int, default=180)
    parser.add_argument("--cdp-url", default="http://127.0.0.1:9222")
    parser.add_argument("--chrome-path", default=CHROME_PATH)
    parser.add_argument("--user-data-dir")
    args = parser.parse_args()

    account = args.account or os.environ.get("NIU_SSO_ACCOUNT")
    password = args.password or os.environ.get("NIU_SSO_PASSWORD")
    cookie = args.cookie or os.environ.get("NIU_SSO_COOKIE")

    port = port_from_url(args.cdp_url)
    user_data_dir = args.user_data_dir or tempfile.mkdtemp(prefix="niu-sso-chrome-")
    chrome_process = None
    browser = None

    try:
        with sync_playwright() as playwright:
            try:
                browser = playwright.chromium.connect_over_cdp(args.cdp_url)
            except Exception:
                chrome_process = launch_chrome(args.chrome_path, port, user_data_dir)
                browser = playwright.chromium.connect_over_cdp(args.cdp_url)

            context = browser.contexts[0]
            page = context.pages[0] if context.pages else context.new_page()

            session_token = None
            if not cookie:
                if not account or not password:
                    page.goto(LOGIN_URL, wait_until="domcontentloaded", timeout=30000)
                    cookie = wait_cookie(context, args.timeout)
                else:
                    context.clear_cookies()
                    cookie = login(page, account, password, args.timeout)
                if cookie:
                    session_token = page.evaluate("sessionStorage.getItem('niu_sso_token')")
            else:
                page.goto(LOGIN_URL, wait_until="domcontentloaded", timeout=30000)
                session_token = page.evaluate("sessionStorage.getItem('niu_sso_token')")

            print("login_cookie=" + ("yes" if cookie else "no"))
            print("session_token=" + ("yes" if session_token else "no"))
            print("cookie_equals_session=" + ("yes" if cookie and cookie == session_token else "no"))

            if not cookie:
                print("no SSO cookie captured")
                return

            bearer = session_token or cookie
            acnt = (account or "").strip().lower()
            endpoints = [
                ("Authorization/info cookie", "GET", ORIGIN + "/SSO/API/Authorization/info", headers(cookie=cookie), None),
                ("Authorization/info bearer", "GET", ORIGIN + "/SSO/API/Authorization/info", headers(bearer=bearer), None),
            ]
            if acnt:
                endpoints.extend([
                    ("GUID cookie", "GET", ORIGIN + "/SSO/API/GUID/" + acnt, headers(cookie=cookie), None),
                    ("GUID bearer", "GET", ORIGIN + "/SSO/API/GUID/" + acnt, headers(bearer=bearer), None),
                ])
            endpoints.extend([
                ("refreshToken cookie", "POST", ORIGIN + "/SSO/API/Login/refreshToken", headers(cookie=cookie, content_type=True), "{}"),
                ("refreshToken bearer", "POST", ORIGIN + "/SSO/API/Login/refreshToken", headers(bearer=bearer, content_type=True), "{}"),
            ])

            for label, method, url, request_headers, body in endpoints:
                response = call(page, url, request_headers, method=method, body=body)
                print(label + " status=" + str(response["status"]) + " " + json.dumps(json_summary(response["text"]), ensure_ascii=False))
    finally:
        if browser is not None:
            try:
                browser.close()
            except Exception:
                pass
        if chrome_process is not None:
            chrome_process.terminate()
        if args.user_data_dir is None:
            shutil.rmtree(user_data_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
