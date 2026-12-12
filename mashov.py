"""Mashov bridge: lets Jarvis see your absences (חיסורים) in Mashov and send justification requests.

Runs next to bridge.py (on the phone, in Termux). Like the home bridge it never opens a port:
  * every few minutes it logs in to Mashov, collects the absences that are not justified yet and sends them
    to Jarvis (api "mashov_report"). Jarvis asks you on Telegram what to do with each one;
  * it asks Jarvis for the decisions you made (api "mashov_poll") and, for each "justify", sends a
    justification request (בקשת הצדקה) to Mashov, then reports the result (api "mashov_result").

Settings live in .env next to this file:
  MASHOV_SCHOOL    school code (סמל מוסד, 6 digits)
  MASHOV_USERNAME  your Mashov username (usually your ID number)
  MASHOV_PASSWORD  your Mashov password
  MASHOV_YEAR      optional, the school year as Mashov counts it (2027 for 2026-27). Default: worked out from today
  MASHOV_DAYS      optional, how many days back to look for absences (default 30)
  MASHOV_WORDS     optional, words that mark an absence event, comma separated (default "חיסור,היעדרות,העדרות")
  MASHOV_DRY_RUN   optional, 1 = never send anything to Mashov, only log what would be sent
  JARVIS_URL, JARVIS_TOKEN   the same values bridge.py uses

The Mashov password stays in .env on this phone and is only sent to Mashov's own login (web.mashov.info).

    python mashov.py          run the bridge
    python mashov.py --probe  log in once and print what Mashov returns (absences, reasons, bells), send nothing
"""
from __future__ import annotations

import datetime as dt
import http.cookiejar
import json
import logging
import os
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
MASHOV_API = os.getenv("MASHOV_API_URL", "https://web.mashov.info/api/")  # override only for tests
SCAN_EVERY = 15 * 60          # how often to look for new absences
POLL_EVERY = 20               # how often to ask Jarvis for your decisions
RELOGIN_EVERY = 3 * 3600      # Mashov sessions expire; log in again well before that

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s", stream=sys.stdout)
log = logging.getLogger("mashov-bridge")


def load_env(path: Path) -> None:
    """Read KEY=VALUE lines into os.environ (no python-dotenv needed)."""
    if not path.exists():
        return
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        os.environ.setdefault(key.strip(), value.strip().strip('"').strip("'"))


def env(name: str, default: str | None = None) -> str:
    value = os.getenv(name, "").strip()
    if value:
        return value
    if default is not None:
        return default
    sys.exit(f"Missing {name} in {HERE / '.env'}")


def school_year(today: dt.date) -> int:
    """Mashov names a school year by the year it ends in: Sept 2026 - June 2027 is 2027."""
    return today.year + 1 if today.month >= 8 else today.year


def day(value) -> str:
    return str(value or "")[:10]


def first(d: dict, *keys, default=None):
    for k in keys:
        if isinstance(d, dict) and d.get(k) not in (None, ""):
            return d[k]
    return default


class MashovError(Exception):
    pass


class Mashov:
    def __init__(self, school: str, year: int, username: str, password: str) -> None:
        self.school, self.year, self.username, self.password = school, year, username, password
        self.jar = http.cookiejar.CookieJar()
        self.opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self.jar))
        self.csrf = ""
        self.guid = ""
        self.logged_in_at = 0.0

    def _request(self, method: str, path: str, body=None, auth: bool = True):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(MASHOV_API + path, data=data, method=method)
        req.add_header("Accept", "application/json, text/plain, */*")
        req.add_header("User-Agent", "Mozilla/5.0 (Linux; Android) JarvisMashovBridge/1.0")
        req.add_header("Origin", "https://web.mashov.info")
        req.add_header("Referer", "https://web.mashov.info/students/main")
        if data is not None:
            req.add_header("Content-Type", "application/json;charset=UTF-8")
        if auth and self.csrf:
            req.add_header("X-Csrf-Token", self.csrf)
        try:
            with self.opener.open(req, timeout=60) as r:
                raw = r.read().decode("utf-8", "replace")
                return r, (json.loads(raw) if raw.strip() else None)
        except urllib.error.HTTPError as e:
            text = e.read().decode("utf-8", "replace")[:300]
            raise MashovError(f"HTTP {e.code} on {method} {path}: {text}") from None

    def login(self) -> None:
        self.jar.clear()
        self.csrf = ""
        payload = {
            "semel": int(self.school), "year": self.year, "username": self.username, "password": self.password,
            "IsBiometric": False, "appName": "info.mashov.students", "apiVersion": "3.20210425",
            "appVersion": "3.20210425", "appBuild": "3.20210425", "deviceUuid": "jarvis-mashov-bridge",
            "devicePlatform": "android", "deviceManufacturer": "termux", "deviceModel": "jarvis", "deviceVersion": "1.0",
        }
        resp, data = self._request("POST", "login", payload, auth=False)
        self.csrf = resp.headers.get("x-csrf-token") or resp.headers.get("X-Csrf-Token") or ""
        token = (data or {}).get("accessToken") or (data or {}).get("credential") or {}
        children = token.get("children") or []
        self.guid = (children[0].get("childGuid") if children else "") or token.get("userId") \
            or (data or {}).get("credential", {}).get("userId", "")
        if not self.guid:
            raise MashovError("Logged in, but Mashov didn't say which student this is")
        self.logged_in_at = time.time()
        log.info("Logged in to Mashov (school %s, year %s)", self.school, self.year)

    def ensure_login(self) -> None:
        if not self.csrf or time.time() - self.logged_in_at > RELOGIN_EVERY:
            self.login()

    def get(self, path: str):
        self.ensure_login()
        try:
            return self._request("GET", path)[1]
        except MashovError as e:
            if "HTTP 401" in str(e) or "HTTP 403" in str(e):
                self.login()  # the session ran out early
                return self._request("GET", path)[1]
            raise

    def put(self, path: str, body):
        self.ensure_login()
        return self._request("PUT", path, body)[1]

    # ------------------------------------------------------------ data

    def bells(self) -> dict[int, tuple[str, str]]:
        """Lesson number -> (start, end), e.g. 3 -> ("09:45", "10:30")."""
        try:
            items = self.get("bells") or []
        except MashovError as e:
            log.warning("No bell times (%s)", e)
            return {}
        out = {}
        for b in items if isinstance(items, list) else []:
            n = first(b, "lessonNumber", "lesson", "hour", "number")
            start, end = first(b, "startTime", "start", "from"), first(b, "endTime", "end", "to")
            if n is not None and start:
                out[int(n)] = (str(start)[-8:][:5] if "T" in str(start) else str(start)[:5],
                               (str(end)[-8:][:5] if "T" in str(end) else str(end)[:5]) if end else "")
        return out

    def reasons(self) -> list[dict]:
        """The school's justification reasons (סיבות הצדקה): [{"id": 3, "name": "מחלה"}, ...]."""
        for path in (f"students/{self.guid}/justifications", "justifications", "justifications/active/inactive",
                     "justifications/used"):
            try:
                items = self.get(path)
            except MashovError:
                continue
            out = []
            for r in items if isinstance(items, list) else []:
                rid = first(r, "justificationId", "code", "id")
                name = first(r, "justification", "name", "displayName")
                hidden = r.get("hidden") or r.get("active") is False
                if rid is not None and name and not hidden:
                    out.append({"id": int(rid), "name": str(name)})
            if out:
                return out
        return []

    def behave(self, start: dt.date, end: dt.date) -> list[dict]:
        q = f"?start={start.isoformat()}&end={end.isoformat()}"
        try:
            items = self.get(f"students/{self.guid}/behave{q}")
        except MashovError:
            items = self.get(f"students/{self.guid}/behave")
        return items if isinstance(items, list) else []

    def requests(self, start: dt.date, end: dt.date) -> list[dict]:
        try:
            items = self.get(f"students/{self.guid}/justificationrequests?start={start.isoformat()}&end={end.isoformat()}")
        except MashovError as e:
            log.warning("Couldn't read justification requests (%s)", e)
            return []
        return items if isinstance(items, list) else []

    def request_justification(self, date: str, lesson_from: int, lesson_to: int, reason_id: int, remark: str):
        """Send a justification request (בקשת הצדקה) for lessons on one day; the school still has to approve it."""
        body = {
            "studentGuid": self.guid, "justificationId": int(reason_id),
            "startDate": f"{date}T00:00:00", "endDate": f"{date}T00:00:00",
            "startLesson": int(lesson_from), "endLesson": int(lesson_to),
            "remark": remark or "", "status": 0,
        }
        return self.put(f"students/{self.guid}/justificationRequests", body), body


def is_absence(event: dict, words: list[str]) -> bool:
    name = str(event.get("achvaName") or "")
    return any(w and w in name for w in words)


def is_justified(event: dict) -> bool:
    jid = event.get("justificationId")
    justified = event.get("justified")
    if isinstance(jid, (int, float)) and jid > 0:
        return True
    return isinstance(justified, (int, float)) and justified > 0


def covered_by_request(event: dict, requests: list[dict]) -> bool:
    """An absence that already has a pending or approved request (status 0/1/2) is left alone."""
    d = day(event.get("lessonDate"))
    lesson = event.get("lesson")
    for r in requests:
        if r.get("status") == 3:  # rejected: you may want to ask again
            continue
        if not (day(r.get("startDate")) <= d <= day(r.get("endDate") or r.get("startDate"))):
            continue
        lo, hi = r.get("startLesson"), r.get("endLesson")
        if lo is None or hi is None or lesson is None or int(lo) <= int(lesson) <= int(hi):
            return True
    return False


def absences(m: Mashov, days: int, words: list[str], bells: dict) -> list[dict]:
    today = dt.date.today()
    start = today - dt.timedelta(days=days)
    events = m.behave(start, today)
    reqs = m.requests(start, today)
    out = []
    for e in events:
        d = day(e.get("lessonDate"))
        if not d or d < start.isoformat() or not is_absence(e, words) or is_justified(e) or covered_by_request(e, reqs):
            continue
        lesson = int(e.get("lesson") or 0)
        start_t, end_t = bells.get(lesson, ("", ""))
        out.append({
            "key": f"{d}|{lesson}|{e.get('eventCode') or e.get('lessonId') or ''}",
            "date": d, "lesson": lesson, "start": start_t, "end": end_t,
            "subject": str(e.get("subject") or ""), "type": str(e.get("achvaName") or ""),
        })
    out.sort(key=lambda a: (a["date"], a["lesson"]))
    return out


class Jarvis:
    def __init__(self, url: str, token: str) -> None:
        self.url, self.token = url, token

    def call(self, api: str, **payload):
        body = json.dumps({"api": api, "token": self.token, **payload}).encode()
        req = urllib.request.Request(self.url, data=body, method="POST", headers={"Content-Type": "text/plain"})
        with urllib.request.urlopen(req, timeout=60) as r:  # Apps Script answers through a redirect: urllib follows it
            out = json.loads(r.read().decode("utf-8"))
        if not out.get("ok"):
            raise RuntimeError(out.get("error"))
        return out.get("data")


def run_command(m: Mashov, cmd: dict, dry: bool) -> dict:
    """cmd: {"id", "action": "justify", "date", "lessons": [3, 4], "reason_id", "remark"}"""
    if cmd.get("action") == "scan":
        return {"ok": True}
    if cmd.get("action") != "justify":
        return {"ok": False, "error": f"unknown action {cmd.get('action')}"}
    lessons = sorted(int(x) for x in cmd.get("lessons") or [])
    if not lessons or not cmd.get("date") or cmd.get("reason_id") in (None, ""):
        return {"ok": False, "error": "missing date, lessons or reason"}
    # one request per run of consecutive lessons: lessons 2,3,4 and 7 -> 2-4 and 7-7
    runs, cur = [], [lessons[0], lessons[0]]
    for n in lessons[1:]:
        if n == cur[1] + 1:
            cur[1] = n
        else:
            runs.append(cur)
            cur = [n, n]
    runs.append(cur)
    sent = []
    for lo, hi in runs:
        if dry:
            log.info("DRY RUN: would request justification %s lessons %s-%s reason %s remark %r",
                     cmd["date"], lo, hi, cmd["reason_id"], cmd.get("remark", ""))
            sent.append([lo, hi])
            continue
        m.request_justification(cmd["date"], lo, hi, int(cmd["reason_id"]), cmd.get("remark", ""))
        sent.append([lo, hi])
    return {"ok": True, "sent": sent, "dry_run": dry}


def probe() -> None:
    m = Mashov(env("MASHOV_SCHOOL"), int(env("MASHOV_YEAR", str(school_year(dt.date.today())))),
               env("MASHOV_USERNAME"), env("MASHOV_PASSWORD"))
    m.login()
    bells = m.bells()
    print("Bells:", json.dumps(bells, ensure_ascii=False))
    print("Reasons:", json.dumps(m.reasons(), ensure_ascii=False))
    today = dt.date.today()
    events = m.behave(today - dt.timedelta(days=int(env("MASHOV_DAYS", "30"))), today)
    print(f"Behaviour events: {len(events)}")
    for e in events[:15]:
        print("  ", json.dumps({k: e.get(k) for k in ("lessonDate", "lesson", "subject", "achvaName", "justified",
                                                         "justificationId", "justification", "eventCode")},
                                 ensure_ascii=False))
    print("Requests:", json.dumps(m.requests(today - dt.timedelta(days=60), today), ensure_ascii=False)[:1500])
    words = [w.strip() for w in env("MASHOV_WORDS", "חיסור,היעדרות,העדרות").split(",")]
    print("Unjustified absences:", json.dumps(absences(m, int(env("MASHOV_DAYS", "30")), words, bells),
                                              ensure_ascii=False, indent=1))


def main() -> None:
    m = Mashov(env("MASHOV_SCHOOL"), int(env("MASHOV_YEAR", str(school_year(dt.date.today())))),
               env("MASHOV_USERNAME"), env("MASHOV_PASSWORD"))
    jarvis = Jarvis(env("JARVIS_URL"), env("JARVIS_TOKEN"))
    days = int(env("MASHOV_DAYS", "30"))
    words = [w.strip() for w in env("MASHOV_WORDS", "חיסור,היעדרות,העדרות").split(",")]
    dry = env("MASHOV_DRY_RUN", "0") == "1"
    bells, reasons, bells_at = {}, [], 0.0
    last_scan = 0.0
    while True:
        try:
            if time.time() - bells_at > 12 * 3600:  # bell times and reasons rarely change
                m.ensure_login()
                bells, reasons, bells_at = m.bells(), m.reasons(), time.time()
            if time.time() - last_scan > SCAN_EVERY:
                found = absences(m, days, words, bells)
                jarvis.call("mashov_report", absences=found, reasons=reasons, dry_run=dry)
                last_scan = time.time()
                log.info("Reported %d unjustified absences to Jarvis", len(found))
            commands = jarvis.call("mashov_poll") or []
            for cmd in commands:
                try:
                    result = run_command(m, cmd, dry)
                except Exception as e:
                    result = {"ok": False, "error": f"{type(e).__name__}: {e}"}
                log.info("Command %s %s -> %s", cmd.get("action"), cmd.get("date", ""), result)
                jarvis.call("mashov_result", id=cmd.get("id"), result=result)
            if commands:
                last_scan = 0.0  # look again now, so justified lessons drop off the list
            time.sleep(POLL_EVERY)
        except Exception as e:
            log.warning("Loop error: %s", e)
            time.sleep(60)


if __name__ == "__main__":
    load_env(HERE / ".env")
    probe() if "--probe" in sys.argv else main()
