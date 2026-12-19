import logging
import os
from datetime import UTC, datetime

from fastapi import FastAPI
from pydantic import BaseModel

APP_VERSION = os.getenv("APP_VERSION", "0.1.0")
GIT_SHA = os.getenv("GIT_SHA", "unknown")

logger = logging.getLogger("ci-cd-test")

app = FastAPI(title="ci-cd-test", version=APP_VERSION)


class Health(BaseModel):
    status: str
    version: str
    git_sha: str
    time: str


class EchoIn(BaseModel):
    message: str


class EchoOut(BaseModel):
    echo: str
    length: int


@app.get("/")
def root():
    return {"service": "ci-cd-test", "version": APP_VERSION}


@app.get("/healthz", response_model=Health)
def healthz():
    return Health(
        status="ok",
        version=APP_VERSION,
        git_sha=GIT_SHA,
        time=datetime.now(UTC).isoformat(),
    )


@app.get("/add")
def add(a: float, b: float):
    return {"a": a, "b": b, "sum": a + b}


@app.get("/hello")
def hello(name: str = "world"):
    return {"greeting": f"Hello, {name}!"}


@app.post("/echo", response_model=EchoOut)
def echo(payload: EchoIn):
    logger.info("echo called, message length=%d", len(payload.message))
    return EchoOut(echo=payload.message, length=len(payload.message))
