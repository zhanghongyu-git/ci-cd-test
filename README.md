# ci-cd-test

Minimal FastAPI service used to exercise a full CI/CD pipeline that runs
entirely on a local machine — no cloud registry, no remote server.

## Endpoints

| Method | Path       | Description                            |
|--------|------------|----------------------------------------|
| GET    | `/`        | Service name and version               |
| GET    | `/healthz` | Health check, reports the built `git_sha` |
| GET    | `/add`     | `?a=1&b=2` → sum                       |
| GET    | `/hello`   | `?name=CI` → greeting (default `world`) |
| POST   | `/echo`    | `{"message": "hi"}` → echo             |

Interactive docs at `/docs`. Once deployed: <http://localhost:30080/docs>.

## The local stack

Managed-cloud services are replaced by local equivalents:

| Cloud service          | Local stand-in                      | Where it lives        |
|------------------------|-------------------------------------|-----------------------|
| ACR / container registry | `registry:2` container            | `localhost:5001`      |
| AKS / managed Kubernetes | kind cluster                      | context `kind-ci-cd-test` |
| GitHub-hosted runner     | self-hosted runner                | `actions-runner/`     |

The registry is reachable as `localhost:5001` from the host **and** from inside
the cluster, because each kind node carries a containerd mirror pointing at
`http://registry:5000`. That means one image string works everywhere, so the
Deployment needs no separate in-cluster address and no pull secret.

Port `5001` rather than `5000`: on macOS, ControlCenter (AirPlay Receiver) owns 5000.

## Setting up the lab

```bash
./scripts/bootstrap-lab.sh            # idempotent; reuses what exists
RECREATE=1 ./scripts/bootstrap-lab.sh # tear the cluster down and rebuild
```

This starts the registry, creates the cluster from `kind/cluster.yaml`, joins the
registry to the `kind` Docker network, writes the containerd mirror on every node,
and waits for the node to be Ready.

## Local development

```bash
pip install -r requirements-dev.txt
uvicorn app.main:app --reload
```

Run exactly what the pipeline runs:

```bash
ruff check . && pytest -v
```

Deploy by hand:

```bash
SHA=$(git rev-parse --short=7 HEAD)
docker build --build-arg GIT_SHA=$SHA -t localhost:5001/ci-cd-test:sha-$SHA .
docker push localhost:5001/ci-cd-test:sha-$SHA
./scripts/deploy.sh localhost:5001/ci-cd-test:sha-$SHA $SHA
```

## Pipeline

`.github/workflows/ci-cd.yml`, triggered by pushes to `main` and by pull requests:

1. **test** — ruff + pytest on `ubuntu-latest`. A clean cloud VM, so an incomplete
   `requirements.txt` fails here rather than passing by accident on a developer box.
2. **build** — on the self-hosted runner: builds natively (no QEMU), runs the image
   and checks `/healthz` reports the expected `git_sha`, then pushes to the local
   registry. Skipped on pull requests.
3. **deploy** — on the self-hosted runner, `main` only: applies the manifests with
   the image substituted in, waits for the rollout, then verifies over the real
   NodePort path that `/healthz` reports the commit just built.

`concurrency` with `cancel-in-progress` keeps a slow older run from deploying
after a newer commit.

The deploy gate checks the served `git_sha`, not merely HTTP 200 — an old pod
answers 200 perfectly well.

## Running the pipeline

Both self-hosted jobs need the runner listening, Docker Desktop up, and the lab
bootstrapped:

```bash
cd actions-runner && ./run.sh
```

Jobs targeting `runs-on: self-hosted` queue silently when no runner is listening,
so start it before pushing.
