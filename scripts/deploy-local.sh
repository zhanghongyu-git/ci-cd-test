#!/usr/bin/env bash
# 把一个镜像部署到本地 kind 集群。
#
#   ./scripts/deploy-local.sh ghcr.io/zhanghongyu-git/ci-cd-test:sha-2d1f543
#
# 不传参数时默认用本地构建的 ci-cd-test:local。
set -euo pipefail

# 手工执行和 CI 执行的 PATH 不同：runner 以服务方式启动时很精简，
# 找不到 homebrew 装的 kind。这里统一补上。
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

IMAGE="${1:-${IMAGE:-ci-cd-test:local}}"
CLUSTER="${KIND_CLUSTER:-ci-cd-test}"
CONTEXT="kind-${CLUSTER}"
NS="ci-cd-test"

echo "==> 部署 ${IMAGE} 到 kind 集群 ${CLUSTER}"

# 1. 确保镜像在本机。远端镜像先拉下来（私有镜像需要先 docker login ghcr.io）。
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "==> 本地没有该镜像，拉取中"
  docker pull "$IMAGE"
fi

# 2. 塞进 kind 节点。kind 的节点是独立的 docker 容器，看不到宿主机的镜像，
#    必须显式 load —— 这样就不需要给集群配 GHCR 的 imagePullSecret。
echo "==> kind load"
kind load docker-image "$IMAGE" --name "$CLUSTER"

# 3. 应用声明式配置。namespace 必须先单独建 —— `apply -f k8s/` 按文件名
#    字母序处理，deployment 会排在 namespace 之前而找不到目标 namespace。
echo "==> kubectl apply"
kubectl --context "$CONTEXT" apply -f k8s/namespace.yaml
kubectl --context "$CONTEXT" apply -f k8s/

# 4. 滚动更新到目标镜像。
echo "==> 更新镜像"
kubectl --context "$CONTEXT" -n "$NS" set image deployment/api "api=${IMAGE}"

# 5. 等滚动完成。失败就退出非零 —— 这是流水线的门禁。
echo "==> 等待滚动更新"
if ! kubectl --context "$CONTEXT" -n "$NS" rollout status deployment/api --timeout=120s; then
  echo "!! 滚动更新失败，当前状态："
  kubectl --context "$CONTEXT" -n "$NS" get pods -l app=api
  kubectl --context "$CONTEXT" -n "$NS" describe deployment/api | tail -30
  exit 1
fi

# 6. 真的发一个请求验证，而不是只看 pod 是不是 Running。
echo "==> 验证 /healthz"
PF_PORT=18080
kubectl --context "$CONTEXT" -n "$NS" port-forward svc/api ${PF_PORT}:80 >/dev/null 2>&1 &
PF_PID=$!
trap 'kill $PF_PID 2>/dev/null || true' EXIT

for i in $(seq 1 20); do
  if BODY=$(curl -fsS "http://127.0.0.1:${PF_PORT}/healthz" 2>/dev/null); then
    echo "$BODY"
    echo "==> 部署成功"
    exit 0
  fi
  sleep 1
done

echo "!! 服务未能响应健康检查"
kubectl --context "$CONTEXT" -n "$NS" logs -l app=api --tail=50
exit 1
