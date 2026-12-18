#!/usr/bin/env python3
import argparse
import email
import imaplib
import json
import os
import re
import sys
import tempfile
import time
import urllib.parse
from email.header import decode_header
from pathlib import Path

import ddddocr
import requests
from bs4 import BeautifulSoup
from playwright.sync_api import sync_playwright

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sso_login_crawler import ACCEPT, CHROME_PATH, UA, headers, launch_chrome, login, port_from_url

MOODLE_UA = "MoodleMobile/4.5.0 (iPhone; iOS 17.0; Scale/3.00)"
MOBILE_UA = UA
ACADE = "https://acade.niu.edu.tw"
CCSYS = "https://ccsys.niu.edu.tw"
CCSYS1 = "https://ccsys1.niu.edu.tw"
MOODLE = "https://euni.niu.edu.tw"
LEARNING = "https://ep.niu.edu.tw"
POSTAL = "https://ccsys2.niu.edu.tw/GA/Postal/"
CALENDAR = "https://academic.niu.edu.tw/p/412-1003-5555.php"
# The menu's 學籍及畢審 → 註冊作業 → 列印在學證明. The school encrypts the target; it is
# the same for every student and answers with a one-time ccsys StudyProvedSso link.
ENROLLMENT_MENU = ACADE + "/NIU/MenuRedirect.aspx?url=7IKSdWb1hdMFsJ2aLrgQDK3IEVveZFCSYf%2fuA7j7%2bZCmsoWmYp85PtR%2bMKTs7JXYbDCB5aMZyri04%2bt1CbpEqq%2b2x4YOQRKD"
STUDY_PROVED_SSO = re.compile(r"https://ccsys\.niu\.edu\.tw/MvcTeam/AcadeExport/StudyProvedSso\?GUID=[^'\"\s<>]+")

BROWSER_FEATURES = {"login", "grade", "schedule", "library", "events", "enrollment", "leave", "graduation"}
REQUEST_FEATURES = {"attendance", "learning", "postal", "mail", "calendar"}
ALL_FEATURES = ["login", "grade", "schedule", "attendance", "library", "events", "enrollment", "leave", "graduation", "learning", "postal", "mail", "calendar"]


def parse_args():
    parser = argparse.ArgumentParser()
    parser.add_argument("--feature", choices=sorted(BROWSER_FEATURES | REQUEST_FEATURES | {"all"}), default="all")
    parser.add_argument("--account")
    parser.add_argument("--password")
    parser.add_argument("--cookie")
    parser.add_argument("--query")
    parser.add_argument("--mail-count", type=int, default=5)
    parser.add_argument("--timeout", type=int, default=180)
    parser.add_argument("--cdp-url", default="http://127.0.0.1:9222")
    parser.add_argument("--chrome-path", default=CHROME_PATH)
    parser.add_argument("--user-data-dir")
    parser.add_argument("--out")
    return parser.parse_args()


def credentials(args):
    account = args.account or os.environ.get("NIU_SSO_ACCOUNT")
    password = args.password or os.environ.get("NIU_SSO_PASSWORD")
    cookie = args.cookie or os.environ.get("NIU_SSO_COOKIE")
    return account, password, cookie


def sso_cookie(args, context, page, account, password):
    cookie = args.cookie or os.environ.get("NIU_SSO_COOKIE")
    if cookie:
        context.add_cookies([{"name": "niu_sso_at", "value": cookie, "domain": "ccsys1.niu.edu.tw", "path": "/"}])
        return cookie
    if not account or not password:
        raise RuntimeError("SSO account and password are required")
    context.clear_cookies()
    return login(page, account, password, args.timeout)


def fetch_guid(page, cookie, account):
    request_headers = headers(cookie=cookie)
    try:
        response = requests.get(CCSYS1 + "/SSO/API/GUID/" + account.lower(), headers=request_headers, timeout=30)
    except Exception:
        return None
    if response.status_code != 200:
        return None
    try:
        return response.json().get("guid")
    except Exception:
        return None


def acade_login(page, guid):
    page.goto(ACADE + "/NIU/Login.aspx?GUID=" + guid, wait_until="domcontentloaded", timeout=30000)
    page.wait_for_timeout(5000)


def open_main(page, path, fragment, timeout=15):
    page.evaluate("window.frames['mainFrame'].location.href='" + ACADE + path + "'")
    deadline = time.time() + timeout
    while time.time() < deadline:
        for frame in page.frames:
            if fragment in frame.url:
                return frame
        page.wait_for_timeout(500)
    return None


def frame_text(frame, limit=2500):
    if frame is None:
        return ""
    try:
        return frame.locator("body").inner_text()[:limit]
    except Exception:
        return ""


def mvc_login(page, account, password):
    for attempt in range(3):
        try:
            page.goto(CCSYS + "/MvcTeam/Account/Login", wait_until="domcontentloaded", timeout=30000)
        except Exception:
            page.wait_for_timeout(1000)
            continue
        page.wait_for_timeout(1000)
        if "/MvcTeam/" in page.url and "/Account/Login" not in page.url:
            return True
        if page.locator("#Account").count() == 0:
            try:
                text = page.locator("body").inner_text()
            except Exception:
                text = ""
            if "登出" in text:
                return True
            page.wait_for_timeout(2000)
            continue
        try:
            page.fill("#Account", account)
            page.fill("#Password", password)
            page.click('input[type="submit"]')
        except Exception:
            pass
        page.wait_for_timeout(5000)
        if "/MvcTeam/" in page.url and "/Account/Login" not in page.url:
            return True
        try:
            text = page.locator("body").inner_text()
        except Exception:
            text = ""
        if "登出" in text:
            return True
        page.wait_for_timeout(2000)
    return False


def cookie_header(context, host_part):
    parts = []
    for cookie in context.cookies():
        if cookie["name"] == "Path":
            continue
        if host_part in cookie.get("domain", ""):
            parts.append(cookie["name"] + "=" + cookie["value"])
    return "; ".join(parts)


def browser_login_result(page, account, cookie):
    request_headers = headers(cookie=cookie)
    auth_status = None
    auth_payload = {}
    try:
        auth = requests.get(CCSYS1 + "/SSO/API/Authorization/info", headers=request_headers, timeout=30)
        auth_status = auth.status_code
        if auth.status_code == 200:
            auth_payload = auth.json()
    except Exception:
        auth_status = None
    guid = fetch_guid(page, cookie, account) if account else None
    data = auth_payload.get("data") if isinstance(auth_payload, dict) else None
    return {
        "cookie_present": bool(cookie),
        "auth_info_status": auth_status,
        "account": data.get("acnt") if isinstance(data, dict) else None,
        "name": data.get("chName") if isinstance(data, dict) else None,
        "guid_present": bool(guid),
    }


def grade(page, account, password):
    if not mvc_login(page, account, password):
        return {"feature": "grade", "error": "MvcTeam login failed", "url": page.url}
    page.goto(CCSYS + "/MvcTeam/Tutor/StudentCourseScore", wait_until="domcontentloaded", timeout=30000)
    page.wait_for_timeout(5000)
    summary = page.evaluate("""() => {
        const table = document.querySelector('table.table');
        return table ? Array.from(table.querySelectorAll('tr')).map(row => Array.from(row.querySelectorAll('th,td')).map(cell => cell.innerText.trim())) : [];
    }""")
    courses = page.evaluate("""() => Array.from(document.querySelectorAll('#accordion修課紀錄 table.table-striped')).map(table => Array.from(table.querySelectorAll('tr')).slice(1).map(row => Array.from(row.querySelectorAll('td')).map(cell => cell.innerText.trim()))).filter(row => row.length)""")
    return {"feature": "grade", "url": page.url, "summary": summary, "courses": courses[:200]}


def schedule(args, page, account, password):
    cookie = sso_cookie(args, page.context, page, account, password)
    guid = fetch_guid(page, cookie, account)
    if not guid:
        return {"feature": "schedule", "error": "GUID missing"}
    acade_login(page, guid)
    page.set_extra_http_headers({"Referer": ACADE + "/NIU/Application/TKE/TKE22/TKE2240_01.aspx"})
    page.goto(ACADE + "/NIU/Application/TKE/TKE22/TKE2240_01.aspx", wait_until="domcontentloaded", timeout=30000)
    page.wait_for_timeout(5000)
    frame = page.frames[0] if page.frames else None
    dialogs = []
    def handle_dialog(dialog):
        dialogs.append(dialog.message)
        dialog.accept()
    page.on("dialog", handle_dialog)
    clicked = False
    if frame is not None:
        try:
            frame.locator("#QUERY_BTN3").click(timeout=5000)
            clicked = True
        except Exception:
            clicked = False
        page.wait_for_timeout(8000)
    table2 = frame.evaluate("document.getElementById('table2')?.innerText?.slice(0,1500) || null") if frame is not None else None
    return {"feature": "schedule", "url": page.url, "clicked": clicked, "dialog": dialogs, "table2": table2}


def library(args, page, account, password):
    cookie = sso_cookie(args, page.context, page, account, password)
    ticket_headers = headers(cookie=cookie)
    ticket_response = requests.post(CCSYS1 + "/SSO/API/Authorization/qrcode-ticket", headers=ticket_headers, timeout=30)
    ticket_payload = ticket_response.json() if ticket_response.status_code == 200 else {}
    ticket = ticket_payload.get("Ticket") if isinstance(ticket_payload, dict) else None
    if not ticket:
        return {"feature": "library", "error": "ticket missing", "ticket_status": ticket_response.status_code}
    qr_headers = {
        "User-Agent": UA,
        "Accept": ACCEPT,
        "Origin": CCSYS1,
        "Referer": CCSYS1 + "/",
        "Authorization": "Bearer " + ticket,
        "Content-Type": "application/json",
    }
    number_body = json.dumps({"role": "student", "acnt": account.lower()}, ensure_ascii=False)
    number_response = requests.post("https://sso.niu.edu.tw/QRCode/Number/", headers=qr_headers, data=number_body, timeout=30)
    number_payload = number_response.json() if number_response.status_code == 200 else {}
    barcode_body = json.dumps({"ou": "student", "acnt": account.lower()}, ensure_ascii=False)
    barcode_response = requests.post("https://sso.niu.edu.tw/QRCode/Create/Barcode", headers=qr_headers, data=barcode_body, timeout=30)
    return {
        "feature": "library",
        "ticket_status": ticket_response.status_code,
        "number_status": number_response.status_code,
        "number": number_payload.get("no") if isinstance(number_payload, dict) else None,
        "barcode_status": barcode_response.status_code,
        "barcode_length": len(barcode_response.content),
    }


def events(page, account, password):
    session = requests.Session()
    request_headers = {"User-Agent": UA, "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", "Accept-Language": "zh-TW,zh;q=0.9,en;q=0.8"}
    login_page = session.get(CCSYS + "/MvcTeam/Account/Login", headers=request_headers, timeout=30)
    soup = BeautifulSoup(login_page.text, "lxml")
    form = soup.find("form")
    if form is None:
        return {"feature": "events", "error": "MvcTeam login form missing"}
    data = {}
    for field in form.find_all("input"):
        name = field.get("name")
        if name:
            data[name] = field.get("value", "")
    data["Account"] = account
    data["Password"] = password
    login_response = session.post(CCSYS + "/MvcTeam/Account/Login", headers=request_headers, data=data, timeout=30)
    if "登出" not in login_response.text:
        return {"feature": "events", "error": "MvcTeam login failed"}
    def cards(html):
        page_soup = BeautifulSoup(html, "lxml")
        rows = []
        for row in page_soup.select(".row.enr-list-sec"):
            title_node = row.select_one("h3")
            title = title_node.get_text(" ", strip=True) if title_node else ""
            paragraph = ""
            for item in row.find_all("p"):
                text = item.get_text(" ", strip=True)
                if "活動編號" in text:
                    paragraph = text
                    break
            match = re.search(r"活動編號[：:]\s*([0-9]{1,20})", paragraph)
            badges = [badge.get_text(" ", strip=True) for badge in row.select(".badge")]
            calendar_node = row.select_one(".fa-calendar")
            marker_node = row.select_one(".fa-map-marker")
            audience_node = row.select_one(".fa-id-badge")
            capacity_node = row.select_one(".fa-user-plus")
            calendar = calendar_node.parent.get_text(" ", strip=True) if calendar_node and calendar_node.parent else ""
            marker = marker_node.parent.get_text(" ", strip=True) if marker_node and marker_node.parent else ""
            audience = audience_node.parent.get_text(" ", strip=True) if audience_node and audience_node.parent else ""
            capacity = capacity_node.parent.get_text(" ", strip=True) if capacity_node and capacity_node.parent else ""
            rows.append({"title": title, "id": match.group(1) if match else "", "badges": badges, "calendar": calendar, "marker": marker, "audience": audience, "capacity": capacity})
        return rows
    available = cards(session.get(CCSYS + "/MvcTeam/Act", headers=request_headers, timeout=30).text)
    applied = cards(session.get(CCSYS + "/MvcTeam/Act/ApplyMe", headers=request_headers, timeout=30).text)
    return {"feature": "events", "available": available[:100], "applied": applied[:100]}


def enrollment(args, page, account, password):
    cookie = sso_cookie(args, page.context, page, account, password)
    guid = fetch_guid(page, cookie, account)
    if not guid:
        return {"feature": "enrollment", "error": "GUID missing"}
    acade_login(page, guid)
    frame = open_main(page, "/NIU/Application/ENR/ENR50/ENR5020_.aspx?progcd=ENR5020", "ENR5020_01.aspx")
    registration = frame_text(frame, 2500)
    # Since 2026-12 the page has neither the 學號 query field nor the print button.
    controls = frame.evaluate("({query: !!document.getElementById('Q_STNO'), print: !!document.getElementById('GoToPrint'), grid: !!document.getElementById('DataGrid')})") if frame else None
    result = {"feature": "enrollment", "registration": registration, "controls": controls}
    # ccsys serves the certificate only to a session opened from the menu's one-time link.
    # The acade session cookies stay in this browser context.
    menu = page.context.request.get(ENROLLMENT_MENU, headers={"User-Agent": UA}, timeout=30000)
    link = STUDY_PROVED_SSO.search(menu.text())
    result["menu_status"] = menu.status
    result["menu_link_found"] = bool(link)
    if not link:
        return result
    pdf = page.context.request.get(link.group(0), headers={"User-Agent": UA, "Accept": "application/pdf"}, timeout=30000)
    body = pdf.body()
    # Path only: the one-time GUID and the student ID are never printed.
    result.update({"pdf_status": pdf.status, "pdf_final_path": urllib.parse.urlsplit(pdf.url).path.rsplit("/", 1)[0],
                   "pdf_type": pdf.headers.get("content-type"), "pdf_length": len(body), "pdf_head": list(body[:4])})
    return result


def leave(args, page, account, password):
    cookie = sso_cookie(args, page.context, page, account, password)
    guid = fetch_guid(page, cookie, account)
    if not guid:
        return {"feature": "leave", "error": "GUID missing"}
    acade_login(page, guid)
    pages = {}
    for path, fragment in [
        ("/NIU/Application/SEC/SEC20/SEC2010_.aspx?progcd=SEC2010", "SEC2010_02.aspx"),
        ("/NIU/Application/SEC/SEC40/SEC4030_.aspx?progcd=SEC4030", "SEC4030_01.aspx"),
        ("/NIU/Application/SEC/SEC20/SEC2015_.aspx?progcd=SEC2015", "SEC2015_01.aspx"),
    ]:
        frame = open_main(page, path, fragment)
        pages[fragment] = frame_text(frame, 1800)
    return {"feature": "leave", "pages": pages}


def graduation(args, page, account, password):
    cookie = sso_cookie(args, page.context, page, account, password)
    guid = fetch_guid(page, cookie, account)
    if not guid:
        return {"feature": "graduation", "error": "GUID missing"}
    acade_login(page, guid)
    page.set_extra_http_headers({"Referer": ACADE + "/NIU/Application/ENR/ENRG0/ENRG010_03.aspx"})
    page.goto(ACADE + "/NIU/Application/ENR/ENRG0/ENRG010_01.aspx", wait_until="domcontentloaded", timeout=30000)
    page.wait_for_timeout(7000)
    text = page.locator("body").inner_text()[:3000]
    div_b = page.evaluate("document.getElementById('div_B')?.innerText || null")
    fields = page.evaluate("""() => Array.from(document.querySelectorAll('span[ml]')).map(span => {
        const label = span.getAttribute('ml');
        const row = span.closest('tr');
        const value = row?.querySelector('div')?.innerText.trim() || '';
        return {label, value};
    })""")
    return {"feature": "graduation", "url": page.url, "text": text, "div_B": div_b, "fields": fields[:40]}


def moodle_headers(content_type=False):
    result = {"User-Agent": MOODLE_UA, "Accept": ACCEPT, "X-Requested-With": "XMLHttpRequest"}
    if content_type:
        result["Content-Type"] = "application/x-www-form-urlencoded; charset=utf-8"
    return result


def moodle_token(account, password):
    session = requests.Session()
    response = session.post(MOODLE + "/login/token.php", headers=moodle_headers(True), data={"username": account, "password": password, "service": "moodle_mobile_app"}, timeout=30)
    if response.status_code != 200:
        return session, {"error": "token status " + str(response.status_code)}
    try:
        payload = response.json()
    except Exception:
        return session, {"error": "token response not json"}
    return session, payload


def moodle_api(session, token, function, params=None):
    params = params or {}
    query = {"wsfunction": function, "moodlewsrestformat": "json", "wstoken": token}
    query.update(params)
    response = session.post(MOODLE + "/webservice/rest/server.php", params={"wsfunction": function, "moodlewsrestformat": "json"}, headers=moodle_headers(True), data=query, timeout=30)
    try:
        return json.loads(response.text)
    except Exception:
        return {"error": "api response not json", "status": response.status_code}


def moodle_web_login(account, password):
    session = requests.Session()
    request_headers = {"User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", "Accept-Language": "zh-TW,zh;q=0.9,en;q=0.8"}
    ocr = ddddocr.DdddOcr(beta=True, show_ad=False)
    for attempt in range(12):
        login_page = session.get(MOODLE + "/login/index.php", headers=request_headers, timeout=30)
        captcha_page = session.get(MOODLE + "/auth/posbosscaptcha/captcha.php", headers={"User-Agent": request_headers["User-Agent"], "Referer": MOODLE + "/login/index.php"}, timeout=30)
        captcha = ocr.classification(captcha_page.content)
        if len(captcha) != 5:
            continue
        soup = BeautifulSoup(login_page.text, "lxml")
        form = soup.find("form")
        if form is None:
            continue
        data = {}
        for field in form.find_all("input"):
            name = field.get("name")
            if name:
                data[name] = field.get("value", "")
        data["username"] = account
        data["password"] = password
        data["captcha"] = captcha
        response = session.post(MOODLE + "/login/index.php", headers=request_headers, data=data, timeout=30, allow_redirects=True)
        if "登出" in response.text:
            return session
    return None


def attendance(account, password):
    token_session, token_payload = moodle_token(account, password)
    if "token" not in token_payload:
        return {"feature": "attendance", "error": token_payload}
    token = token_payload["token"]
    site = moodle_api(token_session, token, "core_webservice_get_site_info")
    if "userid" not in site:
        return {"feature": "attendance", "error": site}
    user_id = site["userid"]
    courses = moodle_api(token_session, token, "core_enrol_get_users_courses", {"userid": user_id})
    attendance_modules = []
    for course in courses:
        sections = moodle_api(token_session, token, "core_course_get_contents", {"courseid": course["id"]})
        for section in sections:
            for module in section.get("modules", []):
                if module.get("modname") == "attendance":
                    attendance_modules.append({"course": course["shortname"], "module_id": module.get("id"), "instance": module.get("instance"), "name": module.get("name"), "url": module.get("url")})
    if not attendance_modules:
        return {"feature": "attendance", "userid": user_id, "courses": len(courses), "attendance_modules": [], "error": "no attendance module"}
    web_session = moodle_web_login(account, password)
    if web_session is None:
        key_response = moodle_api(token_session, token, "tool_mobile_get_autologin_key", {"privatetoken": token_payload.get("privatetoken")})
        return {"feature": "attendance", "userid": user_id, "courses": len(courses), "attendance_modules": attendance_modules[:20], "autologin_key": key_response, "error": "Moodle web login failed"}
    module_results = []
    selected = None
    for module in attendance_modules:
        response = web_session.get(module["url"] + "&view=5", headers={"User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"}, timeout=30)
        soup = BeautifulSoup(response.text, "lxml")
        text = soup.get_text(" ", strip=True)
        match = re.search(r"已記錄的上課時段:\s*([0-9]+)", text)
        sessions = int(match.group(1)) if match else 0
        summary = []
        records = []
        for table in soup.find_all("table"):
            classes = table.get("class") or []
            rows = table.find_all("tr")
            cells = [[cell.get_text(" ", strip=True) for cell in row.find_all(["th", "td"])] for row in rows]
            if "attlist" in classes:
                summary = cells
            elif "attwidth" in classes:
                records = cells
        module_results.append({"module": module, "status": response.status_code, "sessions": sessions, "summary": summary, "records": records})
        if sessions > 0 and selected is None:
            selected = module_results[-1]
    if selected is None:
        selected = module_results[0] if module_results else None
    return {"feature": "attendance", "userid": user_id, "courses": len(courses), "attendance_modules": attendance_modules[:20], "selected": selected, "modules": module_results[:20]}


def learning(account, password):
    session = requests.Session()
    request_headers = {"User-Agent": MOBILE_UA, "Accept": ACCEPT, "X-Requested-With": "XMLHttpRequest", "Referer": LEARNING + "/login"}
    try:
        login_response = session.post(LEARNING + "/login/student", headers={**request_headers, "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8"}, data={"student_id": account, "password": password}, timeout=30)
        abilities_response = session.get(LEARNING + "/Api/MultLearn", headers=request_headers, timeout=30)
        detail_response = session.get(LEARNING + "/Api/MultLearnDetail?page=1", headers=request_headers, timeout=30)
    except Exception as exc:
        return {"feature": "learning", "error": str(exc)}
    login_payload = {}
    try:
        login_payload = login_response.json()
    except Exception:
        login_payload = {"status": None, "text": login_response.text[:200]}
    abilities = abilities_response.json() if abilities_response.status_code == 200 else {}
    soup = BeautifulSoup(detail_response.text, "lxml")
    rows = []
    for row in soup.select(".learninghours__tbody-row"):
        cells = [cell.get_text(" ", strip=True) for cell in row.select(".learninghours__td")]
        if cells:
            rows.append(cells)
    return {"feature": "learning", "login_status": login_response.status_code, "login": login_payload, "abilities_status": abilities_response.status_code, "abilities": abilities.get("Data") if isinstance(abilities, dict) else None, "detail_status": detail_response.status_code, "records": rows[:80]}


def postal(query):
    session = requests.Session()
    request_headers = {"User-Agent": MOBILE_UA, "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", "Accept-Language": "zh-TW,zh;q=0.9,en;q=0.8"}
    page_response = session.get(POSTAL, headers=request_headers, timeout=30)
    soup = BeautifulSoup(page_response.text, "lxml")
    form = soup.find("form")
    data = {}
    for field in form.find_all(["input", "textarea"]):
        name = field.get("name")
        if name:
            data[name] = field.get("value", "")
    if query:
        if query.isdigit():
            data["Key_BillID"] = query
        else:
            data["Key_name"] = query
    data["Btn_Search"] = "開始查詢"
    result_response = session.post(POSTAL, headers=request_headers, data=data, timeout=30)
    result_soup = BeautifulSoup(result_response.text, "lxml")
    grid = result_soup.find("table", id="RadGrid1_ctl00")
    rows = []
    if grid:
        for row in grid.find_all("tr"):
            rows.append([cell.get_text(" ", strip=True) for cell in row.find_all(["th", "td"])])
    return {"feature": "postal", "query": query, "status": result_response.status_code, "rows": rows[:50]}


def decode_text(value):
    parts = decode_header(value)
    result = []
    for part, encoding in parts:
        if isinstance(part, bytes):
            result.append(part.decode(encoding or "utf-8", "replace"))
        else:
            result.append(part)
    return "".join(result)


def mail(account, password, count):
    client = imaplib.IMAP4_SSL("mail.niu.edu.tw", 993, timeout=30)
    client.login(account, password)
    client.select("INBOX")
    search_result = client.search(None, "ALL")
    sequence = search_result[1][0].split()
    selected = sequence[-count:] if count > 0 else sequence
    messages = []
    for seq in selected:
        fetch_result = client.fetch(seq, "(BODY.PEEK[HEADER.FIELDS (SUBJECT FROM DATE TO)])")
        raw = fetch_result[1][0][1]
        message = email.message_from_bytes(raw)
        subject = message.get("Subject", "")
        sender = message.get("From", "")
        date = message.get("Date", "")
        messages.append({"subject": decode_text(subject), "from": decode_text(sender), "date": date})
    client.logout()
    return {"feature": "mail", "count": len(messages), "messages": messages}


def calendar():
    response = requests.get(CALENDAR, headers={"User-Agent": MOBILE_UA, "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"}, timeout=30)
    soup = BeautifulSoup(response.text, "lxml")
    links = []
    for anchor in soup.find_all("a"):
        href = anchor.get("href")
        if href and ".pdf" in href.lower():
            links.append(urllib.parse.urljoin(CALENDAR, href))
    return {"feature": "calendar", "status": response.status_code, "pdf_links": links}


def run(args, browser, context, page, account, password):
    feature = args.feature
    if feature == "all":
        results = {}
        original = args.feature
        for name in ALL_FEATURES:
            args.feature = name
            try:
                results[name] = run(args, browser, context, page, account, password)
            except Exception as exc:
                results[name] = {"feature": name, "error": str(exc)}
        args.feature = original
        return results
    if feature == "login":
        cookie = sso_cookie(args, context, page, account, password)
        if cookie and not args.cookie:
            args.cookie = cookie
        return browser_login_result(page, account, cookie)
    if feature == "grade":
        return grade(page, account, password)
    if feature == "schedule":
        return schedule(args, page, account, password)
    if feature == "library":
        return library(args, page, account, password)
    if feature == "events":
        return events(page, account, password)
    if feature == "enrollment":
        return enrollment(args, page, account, password)
    if feature == "leave":
        return leave(args, page, account, password)
    if feature == "graduation":
        return graduation(args, page, account, password)
    if feature == "attendance":
        return attendance(account, password)
    if feature == "learning":
        return learning(account, password)
    if feature == "postal":
        return postal(args.query or account)
    if feature == "mail":
        return mail(account, password, args.mail_count)
    if feature == "calendar":
        return calendar()
    raise RuntimeError("unknown feature")


def main():
    args = parse_args()
    account, password, cookie = credentials(args)
    if args.feature == "all" and (not account or not password):
        raise RuntimeError("account and password are required for all")
    if args.feature == "login" and not cookie and (not account or not password):
        raise RuntimeError("account and password are required for login")
    if args.feature in BROWSER_FEATURES or args.feature == "all":
        port = port_from_url(args.cdp_url)
        user_data_dir = args.user_data_dir or tempfile.mkdtemp(prefix="niu-school-chrome-")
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
                result = run(args, browser, context, page, account, password)
        finally:
            if browser is not None:
                try:
                    browser.close()
                except Exception:
                    pass
            if chrome_process is not None:
                chrome_process.terminate()
    else:
        result = run(args, None, None, None, account, password)
    text = json.dumps(result, ensure_ascii=False, indent=2)
    if args.out:
        Path(args.out).write_text(text, encoding="utf-8")
    print(text)


if __name__ == "__main__":
    main()
