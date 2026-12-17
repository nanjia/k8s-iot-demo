"""设备测温数据上报服务（演示项目）

对外接口:
  GET  /                 简易页面，展示最近上报的数据
  GET  /healthz          存活探针：只检查进程本身
  GET  /readyz           就绪探针：检查数据库是否可用
  POST /api/v1/points    上报一条测点数据
  GET  /api/v1/points    查询测点数据
  GET  /api/v1/stats     按设备聚合统计（最近 1 小时）
"""
import os
from datetime import datetime, timezone

import psycopg
from fastapi import FastAPI, HTTPException, Query
from fastapi.responses import HTMLResponse
from pydantic import BaseModel, Field

DB_CONF = dict(
    host=os.getenv("PGHOST", "localhost"),
    port=int(os.getenv("PGPORT", "5432")),
    dbname=os.getenv("PGDATABASE", "telemetry"),
    user=os.getenv("PGUSER", "telemetry"),
    password=os.getenv("PGPASSWORD", ""),
    connect_timeout=3,
)

APP_ENV = os.getenv("APP_ENV", "dev")
APP_VERSION = os.getenv("APP_VERSION", "0.2.0")
SERVICE_NAME = "telemetry-api"

app = FastAPI(title="Telemetry API", version="0.1.0")


def get_conn():
    return psycopg.connect(**DB_CONF)


class PointIn(BaseModel):
    device_id: str = Field(..., min_length=1, max_length=64)
    metric: str = Field("temperature", max_length=32)
    value: float
    reported_at: datetime | None = None


@app.get("/healthz")
def healthz():
    return {"status": "ok", "env": APP_ENV}


@app.get("/version")
def version():
    return {"service": SERVICE_NAME, "version": APP_VERSION}


@app.get("/readyz")
def readyz():
    try:
        with get_conn() as conn, conn.cursor() as cur:
            cur.execute("SELECT 1")
        return {"status": "ready"}
    except Exception as exc:  # 数据库不可用 -> 摘流量
        raise HTTPException(status_code=503, detail=f"db not ready: {exc}")


@app.post("/api/v1/points", status_code=201)
def create_point(p: PointIn):
    ts = p.reported_at or datetime.now(timezone.utc)
    with get_conn() as conn, conn.cursor() as cur:
        cur.execute(
            """INSERT INTO telemetry_point (device_id, metric, value, reported_at)
               VALUES (%s, %s, %s, %s)
               RETURNING id, created_at""",
            (p.device_id, p.metric, p.value, ts),
        )
        rid, created = cur.fetchone()
        conn.commit()
    return {"id": rid, "device_id": p.device_id, "value": p.value, "created_at": created}


@app.get("/api/v1/points")
def list_points(
    device_id: str | None = None,
    limit: int = Query(20, ge=1, le=200),
):
    sql = """SELECT id, device_id, metric, value, reported_at
             FROM telemetry_point
             {where}
             ORDER BY reported_at DESC
             LIMIT %s"""
    where = "WHERE device_id = %s" if device_id else ""
    args = (device_id, limit) if device_id else (limit,)
    try:
        with get_conn() as conn, conn.cursor() as cur:
            cur.execute(sql.format(where=where), args)
            rows = cur.fetchall()
    except psycopg.errors.UndefinedTable:
        raise HTTPException(status_code=503, detail="表还没建好，等 migrate Job 跑完")
    return [
        {"id": r[0], "device_id": r[1], "metric": r[2], "value": r[3], "reported_at": r[4]}
        for r in rows
    ]


@app.get("/api/v1/stats")
def stats():
    sql = """
        SELECT device_id,
               count(*)          AS samples,
               round(avg(value)::numeric, 2) AS avg_value,
               max(value)        AS max_value,
               min(value)        AS min_value
        FROM telemetry_point
        WHERE reported_at > now() - interval '1 hour'
        GROUP BY device_id
        ORDER BY device_id
    """
    with get_conn() as conn, conn.cursor() as cur:
        cur.execute(sql)
        rows = cur.fetchall()
    return [
        {"device_id": r[0], "samples": r[1], "avg": float(r[2]) if r[2] is not None else None,
         "max": r[3], "min": r[4]}
        for r in rows
    ]


@app.get("/", response_class=HTMLResponse)
def index():
    try:
        with get_conn() as conn, conn.cursor() as cur:
            cur.execute(
                """SELECT device_id, metric, value, reported_at
                   FROM telemetry_point ORDER BY reported_at DESC LIMIT 15"""
            )
            rows = cur.fetchall()
    except Exception as exc:
        return f"<h3>读取数据失败：{exc}</h3>"
    body = "".join(
        f"<tr><td>{r[0]}</td><td>{r[1]}</td><td>{r[2]}</td><td>{r[3]:%Y-%m-%d %H:%M:%S}</td></tr>"
        for r in rows
    ) or "<tr><td colspan='4'>暂无数据，先 POST 几条试试</td></tr>"
    return f"""<html><head><meta charset="utf-8"><title>{SERVICE_NAME}</title>
<style>body{{font-family:system-ui;margin:2rem}}table{{border-collapse:collapse}}
td,th{{border:1px solid #ccc;padding:6px 12px}}th{{background:#f5f5f5}}</style></head>
<body><h2>{SERVICE_NAME}（{APP_ENV}）</h2>
<p>Pod 主机名：{os.getenv('HOSTNAME','-')}</p>
<table><tr><th>设备</th><th>指标</th><th>数值</th><th>上报时间</th></tr>{body}</table>
</body></html>"""