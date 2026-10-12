# ci-cd-test

Minimal FastAPI service used to exercise an automated CI/CD pipeline.

## Endpoints

| Method | Path       | Description                |
|--------|------------|----------------------------|
| GET    | `/`        | Service name and version   |
| GET    | `/healthz` | Health check               |
| GET    | `/add`     | `?a=1&b=2` → sum           |
| POST   | `/echo`    | `{"message": "hi"}` → echo |

Interactive docs at `/docs`.

## Local development

```bash
pip install -r requirements-dev.txt
uvicorn app.main:app --reload
```

Run the checks the pipeline runs:

```bash
ruff check . && pytest -v
```

## Docker

```bash
docker compose up --build
```

## Pipeline

`.github/workflows/ci-cd.yml`:

1. **test** — ruff + pytest on every push and PR.
2. **build-and-push** — builds the image, pushes to GHCR (`ghcr.io/<owner>/ci-cd-test`), then smoke-tests `/healthz` against the pushed image. Skipped on PRs.
3. **deploy** — runs only on `main`; currently a placeholder to swap for your real target.
