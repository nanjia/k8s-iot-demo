"""接口冒烟测试：不连数据库，只校验应用能加载、路由齐全。"""
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "app"))

from fastapi.testclient import TestClient  # noqa: E402

import main  # noqa: E402

client = TestClient(main.app)


def test_healthz():
    r = client.get("/healthz")
    assert r.status_code == 200
    assert r.json()["status"] == "ok"


def test_routes_registered():
    paths = {route.path for route in main.app.routes}
    for p in ("/healthz", "/readyz", "/version", "/api/v1/points", "/api/v1/stats", "/"):
        assert p in paths, f"缺少路由 {p}"


def test_version():
    r = client.get("/version")
    assert r.status_code == 200
    assert r.json()["service"] == "telemetry-api"


def test_point_payload_validation():
    # device_id 必填，缺失应返回 422（这一步不碰数据库）
    assert client.post("/api/v1/points", json={"value": 1.0}).status_code == 422
    # value 必须是数字
    assert client.post("/api/v1/points", json={"device_id": "d1", "value": "abc"}).status_code == 422