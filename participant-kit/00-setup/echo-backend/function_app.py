"""Azure Functions entry point for the Advanced APIM class echo backend.

Python v2 programming model. Deployed unchanged to every echo Function App.

HTTP   /api/{scope}/{path}   echo, failure and latency simulation
Timer  traffic_tick          telemetry generator (enabled in ONE app only)

App Service Authentication (Microsoft Entra) sits in front of the HTTP
function, so only callers that present a valid token for the class API
registration get in. The function itself therefore uses anonymous auth level.
"""

import asyncio
import json
import logging
import os
import threading
import time
from datetime import datetime, timezone

import azure.functions as func

import simcore

app = func.FunctionApp(http_auth_level=func.AuthLevel.ANONYMOUS)


@app.route(route="{scope}/{*path}", methods=["GET", "POST", "PUT", "PATCH", "DELETE"])
async def echo(req: func.HttpRequest) -> func.HttpResponse:
    scope = req.route_params.get("scope") or ""
    path = req.route_params.get("path") or ""
    headers = {name.lower(): value for name, value in req.headers.items()}
    result = simcore.evaluate_request(
        req.method,
        scope,
        path,
        dict(req.params),
        headers,
        os.environ,
        datetime.now(timezone.utc),
    )
    if result["delay_ms"] > 0:
        await asyncio.sleep(result["delay_ms"] / 1000.0)
    return func.HttpResponse(
        body=json.dumps(result["body"]),
        status_code=result["status"],
        headers=result["headers"],
        mimetype="application/json",
    )


@app.timer_trigger(schedule="0 * * * * *", arg_name="timer", run_on_startup=False, use_monitor=False)
def traffic_tick(timer: func.TimerRequest) -> None:
    config = simcore.load_generator_config(os.environ)
    if not config["enabled"] or not config["targets"]:
        return
    now = datetime.now(timezone.utc)
    totals = {}
    lock = threading.Lock()

    def run_target(target):
        specs = simcore.plan_minute(now, target, config["t0"], config["override"])
        counts = simcore.execute_plan(target, specs, time.sleep, time.monotonic)
        with lock:
            totals[target.get("name", "?")] = counts

    threads = [threading.Thread(target=run_target, args=(target,), daemon=True) for target in config["targets"]]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(timeout=55)
    logging.warning("traffic_tick %s %s", now.strftime("%H:%M"), json.dumps(totals))
