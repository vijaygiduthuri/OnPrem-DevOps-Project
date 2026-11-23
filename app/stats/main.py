"""Mini Status Hub - stats service.

Owns the data side of the app:
  * visitor counter, persisted in PostgreSQL
  * project config, read from OpenBao (token auth locally, Kubernetes auth in-cluster)
  * pod inventory, read from the Kubernetes API when running in a cluster
"""

import os
import socket
import threading
import time
from contextlib import asynccontextmanager
from pathlib import Path

import httpx
import psycopg
from fastapi import FastAPI, Response

APP_VERSION = os.getenv("APP_VERSION", "dev")
HOSTNAME = socket.gethostname()

DB_DSN = (
    f"host={os.getenv('DB_HOST', 'localhost')} "
    f"port={os.getenv('DB_PORT', '5432')} "
    f"dbname={os.getenv('DB_NAME', 'statushub')} "
    f"user={os.getenv('DB_USER', 'statushub')} "
    f"password={os.getenv('DB_PASSWORD', '')} "
    "connect_timeout=3"
)

# OpenBao: BAO_AUTH is one of "token", "kubernetes" or "none".
BAO_ADDR = os.getenv("BAO_ADDR", "").rstrip("/")
BAO_AUTH = os.getenv("BAO_AUTH", "none")
BAO_TOKEN = os.getenv("BAO_TOKEN", "")
BAO_ROLE = os.getenv("BAO_ROLE", "stats")
BAO_K8S_MOUNT = os.getenv("BAO_K8S_MOUNT", "kubernetes")
BAO_KV_MOUNT = os.getenv("BAO_KV_MOUNT", "secret")
BAO_SECRET_PATH = os.getenv("BAO_SECRET_PATH", "mini-status-hub/config")
FALLBACK_TITLE = os.getenv("PROJECT_TITLE", "On-Prem DevOps on AWS")
SECRET_CACHE_SECONDS = 60

# Kubernetes: only used when a service account token is mounted.
SA_DIR = Path("/var/run/secrets/kubernetes.io/serviceaccount")
POD_NAMESPACE = os.getenv("POD_NAMESPACE", "")
POD_LABEL_SELECTOR = os.getenv("POD_LABEL_SELECTOR", "app.kubernetes.io/part-of=mini-status-hub")

_schema_ready = False
_secret_cache: dict = {"expires": 0.0, "value": None}
_secret_lock = threading.Lock()


def ensure_schema() -> None:
    global _schema_ready
    if _schema_ready:
        return
    with psycopg.connect(DB_DSN) as conn:
        conn.execute(
            "CREATE TABLE IF NOT EXISTS visitors ("
            " id INT PRIMARY KEY, count BIGINT NOT NULL DEFAULT 0)"
        )
        conn.execute("INSERT INTO visitors (id, count) VALUES (1, 0) ON CONFLICT (id) DO NOTHING")
    _schema_ready = True


def read_visitors() -> dict:
    try:
        ensure_schema()
        with psycopg.connect(DB_DSN) as conn:
            row = conn.execute("SELECT count FROM visitors WHERE id = 1").fetchone()
        return {"status": "up", "visitors": row[0]}
    except Exception as exc:  # report, don't crash the status page
        return {"status": "down", "visitors": None, "error": str(exc).splitlines()[0]}


def increment_visitors() -> int:
    ensure_schema()
    with psycopg.connect(DB_DSN) as conn:
        row = conn.execute(
            "UPDATE visitors SET count = count + 1 WHERE id = 1 RETURNING count"
        ).fetchone()
    return row[0]


def _bao_token(client: httpx.Client) -> str:
    if BAO_AUTH == "token":
        return BAO_TOKEN
    # Kubernetes auth: trade the pod's service account JWT for an OpenBao token.
    jwt = (SA_DIR / "token").read_text()
    resp = client.post(
        f"{BAO_ADDR}/v1/auth/{BAO_K8S_MOUNT}/login", json={"role": BAO_ROLE, "jwt": jwt}
    )
    resp.raise_for_status()
    return resp.json()["auth"]["client_token"]


def read_project_config() -> dict:
    if BAO_AUTH == "none" or not BAO_ADDR:
        return {"source": "env", "data": {"project_title": FALLBACK_TITLE}}

    with _secret_lock:
        if _secret_cache["value"] and _secret_cache["expires"] > time.time():
            return _secret_cache["value"]
        try:
            with httpx.Client(timeout=3) as client:
                token = _bao_token(client)
                resp = client.get(
                    f"{BAO_ADDR}/v1/{BAO_KV_MOUNT}/data/{BAO_SECRET_PATH}",
                    headers={"X-Vault-Token": token},
                )
                resp.raise_for_status()
            value = {"source": f"openbao ({BAO_AUTH} auth)", "data": resp.json()["data"]["data"]}
            _secret_cache.update(value=value, expires=time.time() + SECRET_CACHE_SECONDS)
            return value
        except Exception as exc:
            return {
                "source": "env (openbao unavailable)",
                "error": str(exc).splitlines()[0],
                "data": {"project_title": FALLBACK_TITLE},
            }


def list_pods() -> dict:
    token_file = SA_DIR / "token"
    if not token_file.exists():
        return {"available": False, "reason": "not running in Kubernetes"}
    namespace = POD_NAMESPACE or (SA_DIR / "namespace").read_text().strip()
    try:
        with httpx.Client(timeout=3, verify=str(SA_DIR / "ca.crt")) as client:
            resp = client.get(
                f"https://kubernetes.default.svc/api/v1/namespaces/{namespace}/pods",
                params={"labelSelector": POD_LABEL_SELECTOR},
                headers={"Authorization": f"Bearer {token_file.read_text()}"},
            )
            resp.raise_for_status()
    except Exception as exc:
        return {"available": False, "reason": str(exc).splitlines()[0]}

    pods = []
    for item in resp.json()["items"]:
        statuses = item["status"].get("containerStatuses", [])
        pods.append(
            {
                "name": item["metadata"]["name"],
                "component": item["metadata"].get("labels", {}).get("app.kubernetes.io/component", ""),
                "phase": item["status"].get("phase", "Unknown"),
                "ready": bool(statuses) and all(s.get("ready") for s in statuses),
                "node": item["spec"].get("nodeName", ""),
            }
        )
    return {"available": True, "namespace": namespace, "count": len(pods), "pods": pods}


@asynccontextmanager
async def lifespan(_: FastAPI):
    try:
        ensure_schema()
    except Exception:
        pass  # DB may not be up yet; ensure_schema retries on first request
    yield


app = FastAPI(title="mini-status-hub-stats", version=APP_VERSION, lifespan=lifespan)


@app.get("/healthz")
def healthz():
    return {"status": "ok"}


@app.get("/readyz")
def readyz(response: Response):
    db = read_visitors()
    if db["status"] != "up":
        response.status_code = 503
    return {"status": db["status"]}


@app.get("/stats")
def stats():
    return {
        "service": "stats",
        "version": APP_VERSION,
        "hostname": HOSTNAME,
        "database": read_visitors(),
        "config": read_project_config(),
        "kubernetes": list_pods(),
    }


@app.post("/visit")
def visit():
    return {"visitors": increment_visitors()}
