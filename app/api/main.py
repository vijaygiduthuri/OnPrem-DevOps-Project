"""Mini Status Hub - api service.

Public-facing API under /api. Aggregates its own identity with data from the
stats service so the frontend can show which pod answered each request.
"""

import os
import socket

import httpx
from fastapi import FastAPI, HTTPException

APP_VERSION = os.getenv("APP_VERSION", "dev")
HOSTNAME = socket.gethostname()
STATS_URL = os.getenv("STATS_URL", "http://localhost:8001").rstrip("/")

app = FastAPI(title="mini-status-hub-api", version=APP_VERSION, docs_url="/api/docs", openapi_url="/api/openapi.json")


@app.get("/healthz")
@app.get("/api/healthz")
def healthz():
    return {"status": "ok"}


@app.get("/readyz")
def readyz():
    return {"status": "ok"}


@app.get("/api/status")
def status():
    api = {"service": "api", "version": APP_VERSION, "hostname": HOSTNAME}
    try:
        resp = httpx.get(f"{STATS_URL}/stats", timeout=5)
        resp.raise_for_status()
        return {"api": api, "stats": resp.json(), "stats_reachable": True}
    except Exception as exc:
        return {"api": api, "stats": None, "stats_reachable": False, "error": str(exc).splitlines()[0]}


@app.post("/api/visit")
def visit():
    try:
        resp = httpx.post(f"{STATS_URL}/visit", timeout=5)
        resp.raise_for_status()
        return resp.json()
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"stats unavailable: {exc}") from exc
