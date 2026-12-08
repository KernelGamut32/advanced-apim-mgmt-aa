"""Unit tests for the echo backend and the telemetry generator plan.

Run from the echo-backend folder:

    python -m unittest discover -s tests -v
"""

import base64
import json
import os
import statistics
import sys
import unittest
from datetime import datetime, timedelta, timezone

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

import simcore  # noqa: E402

NOW = datetime(2026, 12, 14, 18, 30, tzinfo=timezone.utc)
T0 = datetime(2026, 12, 14, 17, 0, tzinfo=timezone.utc)  # 09:00 Pacific
CLASSIC = {"name": "apim-classic", "url": "https://classic.example", "kind": "classic", "keys": {}}
V2 = {"name": "apim-pod1", "url": "https://pod1.example", "kind": "v2", "keys": {"web-app": "k1"}}


def evaluate(scope, path, query=None, headers=None, env=None, method="GET"):
    return simcore.evaluate_request(method, scope, path, query or {}, headers or {}, env or {"ECHO_REGION": "West US 2"}, NOW)


class EchoTests(unittest.TestCase):
    def test_ok_echoes_region_and_scope(self):
        result = evaluate("s07", "ok")
        self.assertEqual(result["status"], 200)
        self.assertEqual(result["delay_ms"], 0)
        self.assertEqual(result["body"]["region"], "West US 2")
        self.assertEqual(result["body"]["scope"], "s07")
        self.assertEqual(result["headers"]["x-echo-region"], "West US 2")

    def test_fail_defaults_to_500(self):
        self.assertEqual(evaluate("s07", "fail")["status"], 500)

    def test_fail_with_status_and_retry_after(self):
        result = evaluate("s07", "fail", {"status": "429", "retryAfter": "45"})
        self.assertEqual(result["status"], 429)
        self.assertEqual(result["headers"]["Retry-After"], "45")

    def test_fail_rejects_success_status(self):
        self.assertEqual(evaluate("s07", "fail", {"status": "200"})["status"], 400)

    def test_slow_default_and_cap(self):
        self.assertEqual(evaluate("s07", "slow")["delay_ms"], 1500)
        self.assertEqual(evaluate("s07", "slow", {"ms": "999999"})["delay_ms"], simcore.MAX_DELAY_MS)

    def test_status_path(self):
        self.assertEqual(evaluate("s07", "status/503")["status"], 503)

    def test_header_simulation_on_any_path(self):
        result = evaluate("fleet", "members/MP1/balance", headers={"x-sim-delay-ms": "250", "x-sim-status": "404"})
        self.assertEqual(result["delay_ms"], 250)
        self.assertEqual(result["status"], 404)

    def test_bad_numbers_fall_back(self):
        result = evaluate("fleet", "x", headers={"x-sim-delay-ms": "abc", "x-sim-status": "nope"})
        self.assertEqual(result["delay_ms"], 0)
        self.assertEqual(result["status"], 200)

    def test_chaos_down_only_for_listed_scope(self):
        env = {"CHAOS_MODE": "down", "CHAOS_SCOPES": "failover", "ECHO_REGION": "West US 2"}
        down = evaluate("failover", "ok", env=env)
        self.assertEqual(down["status"], 503)
        self.assertEqual(down["headers"]["x-echo-chaos"], "down")
        self.assertEqual(evaluate("fleet", "ok", env=env)["status"], 200)

    def test_chaos_wildcard_and_slow(self):
        env = {"CHAOS_MODE": "slow", "CHAOS_SCOPES": "*", "CHAOS_DELAY_MS": "1200"}
        self.assertEqual(evaluate("anything", "ok", env=env)["delay_ms"], 1200)

    def test_client_principal_is_decoded(self):
        principal = {"auth_typ": "aad", "claims": [
            {"typ": "azp", "val": "client-123"},
            {"typ": "http://schemas.microsoft.com/identity/claims/objectidentifier", "val": "oid-456"},
            {"typ": "aud", "val": "api-789"},
        ]}
        encoded = base64.b64encode(json.dumps(principal).encode()).decode().rstrip("=")
        caller = evaluate("s07", "whoami", headers={"x-ms-client-principal": encoded})["body"]["caller"]
        self.assertEqual(caller["appId"], "client-123")
        self.assertEqual(caller["objectId"], "oid-456")
        self.assertEqual(caller["audience"], "api-789")

    def test_garbage_principal_is_ignored(self):
        self.assertIsNone(evaluate("s07", "ok", headers={"x-ms-client-principal": "@@@"})["body"]["caller"])


class GeneratorTests(unittest.TestCase):
    def test_plan_is_deterministic(self):
        first = simcore.plan_minute(NOW, V2, T0, None)
        second = simcore.plan_minute(NOW, V2, T0, None)
        self.assertEqual(first, second)
        self.assertNotEqual(first, simcore.plan_minute(NOW, CLASSIC, T0, None))

    def test_offsets_are_sorted_and_bounded(self):
        offsets = [s["offset"] for s in simcore.plan_minute(NOW, V2, T0, None)]
        self.assertEqual(offsets, sorted(offsets))
        self.assertTrue(all(0 <= o <= 40 for o in offsets))

    def test_volume_follows_a_daily_curve(self):
        peak = simcore.volume_per_minute(NOW.replace(hour=20, minute=0), V2, None)
        trough = simcore.volume_per_minute(NOW.replace(hour=8, minute=0), V2, None)
        self.assertGreater(peak, 2.5 * trough)

    def test_volume_drop_story_hits_v2_only(self):
        moment = T0 - timedelta(hours=11) + timedelta(minutes=10)
        normal = simcore.volume_per_minute(moment, CLASSIC, T0)
        dropped = simcore.volume_per_minute(moment, V2, T0)
        self.assertLess(dropped, 0.2 * normal)

    def test_baggage_error_rate_rises_every_day(self):
        rates = [simcore.baggage_error_rate(T0 - timedelta(days=5) + timedelta(days=d, hours=12), T0) for d in range(8)]
        self.assertEqual(rates, sorted(rates))
        self.assertTrue(all(b > a for a, b in zip(rates, rates[1:])))
        self.assertLess(rates[-1], 0.15)

    def test_east_leads_west_into_the_regional_anomaly(self):
        moment = T0 - timedelta(hours=3, minutes=30) + timedelta(minutes=20)
        east = simcore.latency_factor(moment, CLASSIC, "booking", "", T0, None)
        west = simcore.latency_factor(moment, V2, "booking", "", T0, None)
        self.assertGreater(east, 3.5 * simcore.CLASSIC_LATENCY_FACTOR / 1.0 * 0.9)
        self.assertEqual(west, 1.0)
        later = moment + timedelta(minutes=25)
        self.assertGreater(simcore.latency_factor(later, V2, "booking", "", T0, None), 3.5)
        self.assertEqual(simcore.latency_factor(later, V2, "baggage", "", T0, None), 1.0)

    def test_loyalty_incident_from_calendar_and_override(self):
        during = T0 + timedelta(minutes=60)
        plan = simcore.plan_minute(during, V2, T0, None)
        slow = [int(s["headers"]["x-sim-delay-ms"]) for s in plan if s["path"].endswith("/balance") and s["sub"] in ("web-app", "mobile-app", "kiosk")]
        self.assertTrue(slow)
        self.assertTrue(all(d >= 1800 for d in slow))

        override = {"name": "loyalty-slow", "startUtc": "2026-12-15T20:00:00Z", "minutes": 20}
        when = datetime(2026, 12, 15, 20, 5, tzinfo=timezone.utc)
        delays = []
        for minute in range(10):
            plan = simcore.plan_minute(when + timedelta(minutes=minute), V2, T0, override)
            delays += [int(s["headers"]["x-sim-delay-ms"]) for s in plan if s["path"].endswith("/balance")]
        self.assertTrue(delays and min(delays) >= 1800)
        classic_plan = simcore.plan_minute(when, CLASSIC, T0, override)
        classic_delays = [int(s["headers"]["x-sim-delay-ms"]) for s in classic_plan if s["path"].endswith("/balance")]
        self.assertTrue(all(d < 1800 for d in classic_delays))

    def test_partner_burst_minutes(self):
        hour = NOW.replace(minute=0)
        bursts = 0
        fabrikam = 0
        for minute in range(60):
            plan = simcore.plan_minute(hour + timedelta(minutes=minute), V2, T0, None)
            northwind = sum(1 for s in plan if s["sub"] == "partner-northwind")
            fabrikam += sum(1 for s in plan if s["sub"] == "partner-fabrikam")
            if northwind > 30:
                bursts += 1
        self.assertEqual(bursts, 5)
        self.assertEqual(fabrikam, 480)  # above the 300 per hour quota

    def test_simulated_week_matches_the_designed_stories(self):
        """Simulate backend-side behavior for the stories the labs depend on."""
        targets = [CLASSIC, V2, dict(V2, name="apim-pod2"), dict(V2, name="apim-pod3")]
        start = (T0 - timedelta(days=5)).replace(hour=0, minute=0)
        daily = {}
        delays = {t["name"]: [] for t in targets}
        for step in range(0, 5 * 24 * 60, 7):  # sample every 7th minute for speed
            now = start + timedelta(minutes=step)
            for target in targets:
                for spec in simcore.plan_minute(now, target, T0, None):
                    if spec["sub"] not in ("web-app", "mobile-app", "kiosk"):
                        continue
                    delays[target["name"]].append(int(spec["headers"]["x-sim-delay-ms"]))
                    if spec["api"] == "baggage":
                        bucket = daily.setdefault(now.date(), [0, 0])
                        bucket[0] += 1
                        bucket[1] += 1 if spec["headers"].get("x-sim-status") == "500" else 0
        rates = [errors / total for _, (total, errors) in sorted(daily.items())]
        self.assertEqual(len(rates), 5)
        self.assertTrue(all(b > a for a, b in zip(rates[1:], rates[2:])), rates)

        def p95(values):
            ordered = sorted(values)
            return ordered[int(0.95 * (len(ordered) - 1))]

        p95s = {name: p95(values) for name, values in delays.items()}
        median = statistics.median(p95s.values())
        self.assertGreater(p95s["apim-classic"], 1.5 * median, p95s)
        for name in ("apim-pod1", "apim-pod2", "apim-pod3"):
            self.assertLess(p95s[name], 1.5 * median, p95s)

    def test_execute_plan_counts_statuses_without_real_time(self):
        clock = {"now": 0.0}

        def fake_sleep(seconds):
            clock["now"] += seconds

        def fake_sender(target, spec, timeout):
            return 429 if spec.get("burst") else 200

        plan = simcore.plan_minute(NOW, V2, T0, None)
        counts = simcore.execute_plan(V2, plan, fake_sleep, lambda: clock["now"], sender=fake_sender)
        self.assertEqual(sum(counts.values()), len(plan))
        self.assertLessEqual(clock["now"], 40.0)

    def test_config_parsing_is_forgiving(self):
        config = simcore.load_generator_config({"TRAFFIC_ENABLED": "TRUE", "TRAFFIC_TARGETS": "not json", "CLASS_T0_UTC": "2026-12-14T17:00:00Z"})
        self.assertTrue(config["enabled"])
        self.assertEqual(config["targets"], [])
        self.assertEqual(config["t0"], T0)
        self.assertIsNone(config["override"])


if __name__ == "__main__":
    unittest.main()
