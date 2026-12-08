"""Simulation core for the Advanced APIM class.

Two things live here:

1. The echo backend logic. Every pod has two Function Apps (one per region).
   API Management forwards requests to /api/{scope}/{path}. The backend echoes
   what it saw and can be told to fail or slow down, either by path
   (/fail, /slow, /status/503) or by x-sim-* request headers.

2. The telemetry generator plan. A timer in ONE Function App (the hub pod,
   East US) calls every gateway each minute so that Log Analytics holds
   several days of realistic history before Day 1.

This module uses the Python standard library only, so it can be unit tested
without the Azure Functions runtime. function_app.py wires it to triggers.
"""

import base64
import json
import math
import random
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone

MAX_DELAY_MS = 10000

# --------------------------------------------------------------------------
# Echo backend
# --------------------------------------------------------------------------

_CLAIM_ALIASES = {
    "appId": ("appid", "azp"),
    "objectId": (
        "oid",
        "http://schemas.microsoft.com/identity/claims/objectidentifier",
    ),
    "tenantId": (
        "tid",
        "http://schemas.microsoft.com/identity/claims/tenantid",
    ),
    "audience": ("aud",),
    "issuer": ("iss",),
}


def to_int(value, default, low, high):
    """Parse an int and clamp it. Bad input returns the default."""
    try:
        number = int(str(value).strip())
    except (TypeError, ValueError):
        return default
    return max(low, min(high, number))


def decode_client_principal(header_value):
    """Decode the X-MS-CLIENT-PRINCIPAL header set by App Service Authentication.

    Returns a small dict with the caller's application id, object id, tenant,
    audience and issuer. Returns an empty dict when the header is missing or
    cannot be decoded.
    """
    if not header_value:
        return {}
    try:
        padded = header_value + "=" * (-len(header_value) % 4)
        principal = json.loads(base64.b64decode(padded).decode("utf-8"))
    except (ValueError, UnicodeDecodeError):
        return {}
    claims = {}
    for claim in principal.get("claims", []):
        claim_type = str(claim.get("typ", ""))
        if claim_type and claim_type not in claims:
            claims[claim_type] = claim.get("val")
    result = {}
    for friendly, aliases in _CLAIM_ALIASES.items():
        for alias in aliases:
            if alias in claims:
                result[friendly] = claims[alias]
                break
    return result


def _chaos_applies(scope, env):
    mode = str(env.get("CHAOS_MODE", "off")).strip().lower()
    if mode not in ("down", "slow"):
        return "off"
    scopes = [s.strip().lower() for s in str(env.get("CHAOS_SCOPES", "")).split(",") if s.strip()]
    if "*" in scopes or scope in scopes:
        return mode
    return "off"


def evaluate_request(method, scope, path, query, headers, env, now_utc):
    """Decide how the echo backend answers one request.

    Parameters
    ----------
    method : HTTP method.
    scope  : first path segment after /api (fleet, s07, failover, aux ...).
    path   : the rest of the path, without a leading slash.
    query  : dict of query string parameters.
    headers: dict of request headers with LOWER CASE names.
    env    : mapping of environment variables (app settings).
    now_utc: timezone-aware datetime.

    Returns a dict: status, delay_ms, headers, body.
    """
    scope = (scope or "").strip().lower()
    path = (path or "").strip("/")
    segments = [s for s in path.split("/") if s]
    first = segments[0].lower() if segments else ""

    status = 200
    delay_ms = 0
    extra_headers = {}
    note = "ok"

    # 1. Path-driven behavior, used directly by lab steps.
    if first == "fail":
        status = to_int(query.get("status"), 500, 400, 599)
        note = "forced failure by path"
        retry_after = query.get("retryAfter")
        if retry_after is not None:
            extra_headers["Retry-After"] = str(to_int(retry_after, 30, 1, 86400))
    elif first == "slow":
        delay_ms = to_int(query.get("ms"), 1500, 0, MAX_DELAY_MS)
        note = "forced delay by path"
    elif first == "status" and len(segments) > 1:
        status = to_int(segments[1], 200, 200, 599)
        note = "forced status by path"

    # 2. Header-driven simulation, used by the telemetry generator.
    if "x-sim-delay-ms" in headers:
        delay_ms = to_int(headers.get("x-sim-delay-ms"), delay_ms, 0, MAX_DELAY_MS)
        note = "simulated by header"
    if "x-sim-status" in headers:
        status = to_int(headers.get("x-sim-status"), status, 200, 599)
        note = "simulated by header"

    # 3. Chaos switch (app settings), used by the instructor in Demo 2.A.
    chaos = _chaos_applies(scope, env)
    if chaos == "down":
        status = 503
        delay_ms = 0
        note = "chaos mode: backend down"
        extra_headers["x-echo-chaos"] = "down"
    elif chaos == "slow":
        delay_ms = to_int(env.get("CHAOS_DELAY_MS"), 2500, 0, MAX_DELAY_MS)
        note = "chaos mode: backend slow"
        extra_headers["x-echo-chaos"] = "slow"

    region = env.get("ECHO_REGION") or env.get("REGION_NAME") or "unknown"
    site = env.get("WEBSITE_SITE_NAME") or "local"
    instance = str(env.get("WEBSITE_INSTANCE_ID") or env.get("CONTAINER_NAME") or "local")[:12]

    caller = decode_client_principal(headers.get("x-ms-client-principal"))
    if headers.get("x-ms-client-principal-id") and "objectId" not in caller:
        caller["objectId"] = headers.get("x-ms-client-principal-id")

    body = {
        "service": "aa-echo",
        "scope": scope,
        "path": "/" + path,
        "method": method,
        "region": region,
        "site": site,
        "instance": instance,
        "utc": now_utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "status": status,
        "delayMs": delay_ms,
        "note": note,
        "caller": caller or None,
        "traceparent": headers.get("traceparent"),
    }
    response_headers = {
        "x-echo-region": str(region),
        "x-echo-site": str(site),
        "x-echo-scope": scope,
        "x-echo-instance": instance,
        "Cache-Control": "no-store",
    }
    response_headers.update(extra_headers)
    return {"status": status, "delay_ms": delay_ms, "headers": response_headers, "body": body}


# --------------------------------------------------------------------------
# Telemetry generator
# --------------------------------------------------------------------------

# name -> weight and operations (method, path template, delay low, high, mode in ms)
FLEET_APIS = {
    "flight-status": {
        "weight": 34,
        "ops": [
            ("GET", "/flight-status/flights/AS{num}", 35, 95, 55),
            ("GET", "/flight-status/airports/{apt}/departures", 55, 140, 80),
        ],
    },
    "loyalty": {
        "weight": 22,
        "ops": [
            ("GET", "/loyalty/members/{member}/balance", 110, 260, 150),
            ("POST", "/loyalty/members/{member}/redemptions", 140, 320, 190),
        ],
    },
    "booking": {
        "weight": 18,
        "ops": [
            ("POST", "/booking/reservations", 260, 650, 380),
            ("GET", "/booking/reservations/{pnr}", 180, 420, 250),
        ],
    },
    "baggage": {
        "weight": 14,
        "ops": [("GET", "/baggage/bags/{tag}", 70, 160, 95)],
    },
    "checkin": {
        "weight": 12,
        "ops": [("POST", "/checkin/checkins", 50, 120, 70)],
    },
}

STANDARD_SUBSCRIPTIONS = (("web-app", 45), ("mobile-app", 35), ("kiosk", 20))
AIRPORTS = ("SEA", "ANC", "PDX", "SFO", "LAX", "SAN", "HNL", "JNU", "FAI", "BOI")

BASE_REQUESTS_PER_MINUTE = 22
PEAK_HOUR_UTC = 20  # about noon Pacific time
EPOCH_DAYS_BEFORE_CLASS = 5
CLASSIC_LATENCY_FACTOR = 1.9  # the East US classic gateway is the designed fleet outlier


def parse_utc(text):
    """Parse an ISO 8601 UTC timestamp such as 2026-12-14T17:00:00Z."""
    if not text:
        return None
    cleaned = str(text).strip().replace("Z", "+00:00")
    try:
        value = datetime.fromisoformat(cleaned)
    except ValueError:
        return None
    if value.tzinfo is None:
        value = value.replace(tzinfo=timezone.utc)
    return value.astimezone(timezone.utc)


def in_window(now, start, minutes):
    return start is not None and start <= now < start + timedelta(minutes=minutes)


def ramp(now, start, minutes, peak, up=15, down=10):
    """Multiplier that ramps 1 -> peak, holds, then ramps back to 1."""
    if not in_window(now, start, minutes):
        return 1.0
    elapsed = (now - start).total_seconds() / 60.0
    remaining = minutes - elapsed
    if elapsed < up:
        return 1.0 + (peak - 1.0) * (elapsed / up)
    if remaining < down:
        return 1.0 + (peak - 1.0) * (remaining / down)
    return peak


def day_index(now, t0):
    """Whole UTC days since the generator epoch (5 days before class Day 1)."""
    if t0 is None:
        return 0
    epoch = (t0 - timedelta(days=EPOCH_DAYS_BEFORE_CLASS)).date()
    return max(0, min(14, (now.date() - epoch).days))


def baggage_error_rate(now, t0):
    """5xx rate for the baggage API. It rises every UTC day (Lab 2 task 6)."""
    if t0 is None:
        return 0.01
    return min(0.14, 0.008 * (1.45 ** day_index(now, t0)))


def volume_per_minute(now, target, t0):
    """Mean number of standard requests for one gateway in this minute."""
    hour = now.hour + now.minute / 60.0
    diurnal = 1.0 + 0.5 * math.cos(2.0 * math.pi * (hour - PEAK_HOUR_UTC) / 24.0)
    growth = min(1.6, 1.035 ** day_index(now, t0))
    mean = BASE_REQUESTS_PER_MINUTE * diurnal * growth
    # Story S3: West US 2 traffic drops sharply the night before class.
    if t0 is not None and target.get("kind") == "v2":
        if in_window(now, t0 - timedelta(hours=11), 45):
            mean *= 0.15
    return mean


def _pick_weighted(rng, pairs):
    total = sum(weight for _, weight in pairs)
    roll = rng.uniform(0, total)
    upto = 0.0
    for item, weight in pairs:
        upto += weight
        if roll <= upto:
            return item
    return pairs[-1][0]


def _fill(template, rng):
    return (
        template.replace("{num}", str(rng.randint(100, 899)))
        .replace("{apt}", rng.choice(AIRPORTS))
        .replace("{member}", "MP" + str(rng.randint(100000, 999999)))
        .replace("{pnr}", "".join(rng.choice("ABCDEFGHJKLMNPQRSTUVWXYZ") for _ in range(6)))
        .replace("{tag}", "0027" + str(rng.randint(100000, 999999)))
    )


def latency_factor(now, target, api, op_path, t0, override):
    """Extra backend delay multiplier from the scripted incidents."""
    factor = 1.0
    kind = target.get("kind")
    if kind == "classic":
        factor *= CLASSIC_LATENCY_FACTOR
    if t0 is not None:
        # Story S2: East US degrades first; West US 2 follows 25 minutes later.
        if api in ("booking", "loyalty"):
            east_start = t0 - timedelta(hours=3, minutes=30)
            start = east_start if kind == "classic" else east_start + timedelta(minutes=25)
            factor *= ramp(now, start, 70, 4.0)
    return factor


def loyalty_incident_delay(now, target, api, op_path, t0, override, rng):
    """Story S1: the loyalty balance lookup is slow on the v2 gateways."""
    if api != "loyalty" or not op_path.endswith("/balance") or target.get("kind") != "v2":
        return None
    active = False
    if t0 is not None and in_window(now, t0 + timedelta(minutes=55), 30):
        active = True
    if override and override.get("name") == "loyalty-slow":
        if in_window(now, parse_utc(override.get("startUtc")), to_int(override.get("minutes"), 25, 1, 240)):
            active = True
    if not active:
        return None
    return rng.randint(1800, 3200)


def plan_minute(now, target, t0=None, override=None):
    """Build the list of requests to send to one gateway during this minute.

    The plan is deterministic for a given minute and gateway name, which makes
    the generator testable and the history reproducible.
    """
    now = now.replace(second=0, microsecond=0)
    rng = random.Random("{0:%Y%m%d%H%M}|{1}".format(now, target.get("name", "")))
    specs = []

    mean = volume_per_minute(now, target, t0)
    count = int(mean) + (1 if rng.random() < (mean - int(mean)) else 0)
    api_pairs = [(name, spec["weight"]) for name, spec in FLEET_APIS.items()]

    for _ in range(count):
        api = _pick_weighted(rng, api_pairs)
        method, template, low, high, mode = rng.choice(FLEET_APIS[api]["ops"])
        path = _fill(template, rng)
        headers = {}
        sub = _pick_weighted(rng, STANDARD_SUBSCRIPTIONS)

        delay = rng.triangular(low, high, mode) * latency_factor(now, target, api, template, t0, override)
        incident = loyalty_incident_delay(now, target, api, template, t0, override, rng)
        if incident is not None:
            delay = incident
        headers["x-sim-delay-ms"] = str(int(min(delay, MAX_DELAY_MS)))

        roll = rng.random()
        if api == "flight-status" and roll < 0.02:
            headers["x-sim-status"] = "404"
        elif api == "loyalty" and roll < 0.003:
            headers["x-sim-status"] = "500"
        elif api == "booking":
            if roll < 0.012:
                headers["x-sim-status"] = rng.choice(("500", "503"))
            elif roll < 0.017:
                # Longer than the 3 second forward-request timeout on this API.
                headers["x-sim-delay-ms"] = "5000"
        elif api == "baggage" and roll < baggage_error_rate(now, t0):
            headers["x-sim-status"] = "500"
        elif api == "checkin" and roll < 0.004:
            headers["x-sim-status"] = "502"

        gate = rng.random()
        if gate < 0.003:
            sub = None  # missing key -> 401 raised by API Management
        elif gate < 0.005:
            sub = "invalid"  # wrong key -> 401 raised by API Management
        elif gate < 0.008:
            path = "/" + api + "/not-a-real-route"  # 404 OperationNotFound
            method = "GET"

        specs.append({"method": method, "path": path, "sub": sub, "headers": headers, "api": api})

    # Partner that exhausts its hourly quota (403 from the quota policy).
    for _ in range(8):
        specs.append(
            {
                "method": "GET",
                "path": _fill("/flight-status/flights/AS{num}", rng),
                "sub": "partner-fabrikam",
                "headers": {"x-sim-delay-ms": str(rng.randint(35, 95))},
                "api": "flight-status",
            }
        )

    # Partner that bursts past its rate limit (429 from the rate-limit policy).
    hour_rng = random.Random("{0:%Y%m%d%H}|burst|{1}".format(now, target.get("name", "")))
    burst_minutes = set(hour_rng.sample(range(60), 5))
    burst = 55 if now.minute in burst_minutes else 3
    for _ in range(burst):
        specs.append(
            {
                "method": "GET",
                "path": _fill("/baggage/bags/{tag}", rng),
                "sub": "partner-northwind",
                "headers": {"x-sim-delay-ms": str(rng.randint(70, 160))},
                "api": "baggage",
                "burst": burst > 3,
            }
        )

    # Spread sends across the first 40 seconds; bursts stay inside 5 seconds.
    for spec in specs:
        spec["offset"] = rng.uniform(0, 5) if spec.get("burst") else rng.uniform(0, 40)
    specs.sort(key=lambda s: s["offset"])
    return specs


def _send(target, spec, timeout):
    url = target["url"].rstrip("/") + spec["path"]
    headers = {"User-Agent": "aa-telemetry-generator/1.0"}
    headers.update(spec["headers"])
    sub = spec.get("sub")
    if sub == "invalid":
        headers["Ocp-Apim-Subscription-Key"] = "00000000000000000000000000000000"
    elif sub:
        key = target.get("keys", {}).get(sub)
        if key:
            headers["Ocp-Apim-Subscription-Key"] = key
    data = None
    if spec["method"] in ("POST", "PUT", "PATCH"):
        data = json.dumps({"source": "generator", "api": spec.get("api")}).encode("utf-8")
        headers["Content-Type"] = "application/json"
    request = urllib.request.Request(url, data=data, headers=headers, method=spec["method"])
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            response.read()
            return response.status
    except urllib.error.HTTPError as error:
        return error.code
    except Exception:  # network errors and timeouts are counted, not raised
        return 0


def execute_plan(target, specs, sleep, clock, timeout=8, max_workers=24, sender=_send):
    """Send a minute's plan, honoring each request's offset.

    sleep and clock are injected so tests can run instantly.
    Returns a dict of status code -> count.
    """
    started = clock()
    futures = []
    with ThreadPoolExecutor(max_workers=max_workers) as pool:
        for spec in specs:
            wait = spec.get("offset", 0) - (clock() - started)
            if wait > 0:
                sleep(wait)
            futures.append(pool.submit(sender, target, spec, timeout))
        results = [future.result() for future in futures]
    counts = {}
    for status in results:
        counts[status] = counts.get(status, 0) + 1
    return counts


def load_generator_config(env):
    """Read the generator settings from app settings.

    TRAFFIC_TARGETS  JSON list of {name, url, kind, keys{subscription: key}}
    CLASS_T0_UTC     ISO 8601 UTC start of class Day 1 (optional)
    SCENARIO_OVERRIDE JSON {name, startUtc, minutes} (optional)
    """
    try:
        targets = json.loads(env.get("TRAFFIC_TARGETS", "[]"))
    except ValueError:
        targets = []
    try:
        override = json.loads(env.get("SCENARIO_OVERRIDE", "") or "null")
    except ValueError:
        override = None
    return {
        "enabled": str(env.get("TRAFFIC_ENABLED", "false")).strip().lower() == "true",
        "targets": targets if isinstance(targets, list) else [],
        "t0": parse_utc(env.get("CLASS_T0_UTC")),
        "override": override if isinstance(override, dict) else None,
    }
