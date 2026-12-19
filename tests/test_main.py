from fastapi.testclient import TestClient

from app.main import app

client = TestClient(app)


def test_root():
    r = client.get("/")
    assert r.status_code == 200
    assert r.json()["service"] == "ci-cd-test"


def test_healthz():
    r = client.get("/healthz")
    assert r.status_code == 200
    assert r.json()["status"] == "ok"


def test_add():
    r = client.get("/add", params={"a": 1.5, "b": 2})
    assert r.status_code == 200
    assert r.json()["sum"] == 3.5


def test_hello_default():
    r = client.get("/hello")
    assert r.status_code == 200
    assert r.json() == {"greeting": "Hello, world!"}


def test_hello_name():
    r = client.get("/hello", params={"name": "CI"})
    assert r.json() == {"greeting": "Hello, CI!"}


def test_echo():
    r = client.post("/echo", json={"message": "hello"})
    assert r.status_code == 200
    assert r.json() == {"echo": "hello", "length": 5}


def test_echo_validation():
    assert client.post("/echo", json={}).status_code == 422
