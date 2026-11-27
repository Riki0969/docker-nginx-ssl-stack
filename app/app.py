"""Minimal demo web app: a visit counter persisted in SQLite on a Docker volume.

It exists to show a real stateful service behind the proxy, so the backup
script has meaningful data to protect.
"""

from __future__ import annotations

import os
import socket
import sqlite3
from datetime import UTC, datetime
from pathlib import Path

from flask import Flask, Response, jsonify, render_template_string

DATA_DIR = Path(os.environ.get("DATA_DIR", "/data"))
DB_PATH = DATA_DIR / "app.db"
APP_NAME = os.environ.get("APP_NAME", "Demo app")

app = Flask(__name__)

PAGE = """<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{{ name }}</title>
  <style>
    body { font-family: system-ui, sans-serif; max-width: 40rem; margin: 4rem auto; padding: 0 1rem; color: #1f2937; }
    .card { border: 1px solid #e5e7eb; border-radius: 12px; padding: 2rem; }
    .count { font-size: 3rem; font-weight: 700; color: #059669; }
    code { background: #f3f4f6; padding: .1rem .3rem; border-radius: 4px; }
  </style>
</head>
<body>
  <div class="card">
    <h1>{{ name }}</h1>
    <p>Served over HTTPS by Nginx reverse proxy + Let's Encrypt.</p>
    <p class="count">{{ visits }}</p>
    <p>visits stored in SQLite on the <code>app-data</code> volume.</p>
    <p><small>Container: {{ host }} &middot; {{ now }}</small></p>
  </div>
</body>
</html>
"""


def get_db() -> sqlite3.Connection:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(DB_PATH)
    conn.execute("CREATE TABLE IF NOT EXISTS visits (id INTEGER PRIMARY KEY, ts TEXT NOT NULL)")
    return conn


@app.after_request
def security_headers(response: Response) -> Response:
    response.headers.setdefault("X-Content-Type-Options", "nosniff")
    response.headers.setdefault("X-Frame-Options", "SAMEORIGIN")
    response.headers.setdefault("Referrer-Policy", "strict-origin-when-cross-origin")
    return response


@app.get("/")
def index() -> str:
    now = datetime.now(UTC).isoformat(timespec="seconds")
    with get_db() as conn:
        conn.execute("INSERT INTO visits (ts) VALUES (?)", (now,))
        (visits,) = conn.execute("SELECT COUNT(*) FROM visits").fetchone()
    return render_template_string(
        PAGE, name=APP_NAME, visits=visits, host=socket.gethostname(), now=now
    )


@app.get("/health")
def health() -> tuple[object, int]:
    try:
        with get_db() as conn:
            conn.execute("SELECT 1")
    except sqlite3.Error as exc:
        return jsonify(status="error", detail=str(exc)), 503
    return jsonify(status="ok"), 200


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=8000)
