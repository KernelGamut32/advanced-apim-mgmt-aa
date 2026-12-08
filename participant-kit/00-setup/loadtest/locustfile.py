"""Paced CPU load for the autoscale exercises (Demo 3.A and Lab 5).

Each simulated user calls the gateway's /loadtest/cpu operation once every
PACING_SECONDS. That operation burns gateway CPU inside a policy expression
and never calls a backend, so load is predictable:

    requests per second  = LOCUST_USERS / PACING_SECONDS
    gateway CPU          = requests per second x CPU per request (set by WORK_UNITS)

Azure Load Testing passes these values as environment variables.
Locust itself reads LOCUST_HOST, LOCUST_USERS, LOCUST_SPAWN_RATE and LOCUST_RUN_TIME.
"""

import os

from locust import HttpUser, constant_pacing, task

WORK_UNITS = os.getenv("WORK_UNITS", "20")
APIM_KEY = os.getenv("APIM_KEY", "")
PACING_SECONDS = float(os.getenv("PACING_SECONDS", "1"))


class GatewayUser(HttpUser):
    wait_time = constant_pacing(PACING_SECONDS)

    @task
    def burn_cpu(self):
        self.client.get(
            "/loadtest/cpu?work=" + WORK_UNITS,
            headers={"Ocp-Apim-Subscription-Key": APIM_KEY},
            name="GET /loadtest/cpu",
        )
