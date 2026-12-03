#!/usr/bin/env bash
# 把一个镜像部署到本地 kind 集群,并验证跑起来的确实是它。
#
#   ./scripts/deploy.sh localhost:5001/ci-cd-test:sha-abc1234 abc1234
#
# 第二个参数是期望的 git sha(短),用于校验 /healthz 返回的 git_sha。
# 不传则跳过该校验(例如手工部署本地构建的镜像)。
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

IMAGE="${1:?用法: deploy.sh <image> [expected-git-sha]}"
EXPECT_SHA="${2:-}"
CLUSTER="${KIND_CLUSTER:-ci-cd-test}"
CONTEXT="kind-${CLUSTER}"
NS="ci-cd-test"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "==> 部署 ${IMAGE}"

# 1. namespace 必须先单独建 —— apply -f k8s/ 按文件名字母序处理,
#    deployment 会排在 namespace 之前而找不到目标 namespace。
kubectl --context "$CONTEXT" apply -f "${ROOT}/k8s/namespace.yaml"

# 2. 把镜像替进 manifest 再 apply。一次 apply 就是最终状态,
#    不需要后续 set image,也就不会产生多余的中间 rollout。
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
sed "s|__IMAGE__|${IMAGE}|g" "${ROOT}/k8s/deployment.yaml" > "${TMP}/deployment.yaml"
cp "${ROOT}/k8s/service.yaml" "${TMP}/service.yaml"
kubectl --context "$CONTEXT" apply -f "${TMP}/deployment.yaml" -f "${TMP}/service.yaml"

# 3. 等滚动完成。失败就把现场打出来并退出非零 —— 这是流水线的门禁。
echo "==> 等待滚动更新"
if ! kubectl --context "$CONTEXT" -n "$NS" rollout status deployment/api --timeout=180s; then
  echo "!! 滚动更新失败"
  kubectl --context "$CONTEXT" -n "$NS" get pods -l app=api
  kubectl --context "$CONTEXT" -n "$NS" describe deployment/api | tail -25
  kubectl --context "$CONTEXT" -n "$NS" logs -l app=api --tail=40 --all-containers 2>/dev/null || true
  exit 1
fi

# 4. 验证。走 NodePort(经由 kind 的 extraPortMappings 透出到 30080),
#    这条路径和真实流量一致:Service → endpoints → pod。
#    不用 port-forward —— 它直连单个 pod,绕过 Service,
#    而且失败时容易被别的监听进程冒充成"健康"。
URL="http://localhost:30080/healthz"
echo "==> 验证 ${URL}"
BODY=""
for i in $(seq 1 30); do
  if BODY="$(curl -fsS --connect-timeout 2 --max-time 5 "$URL" 2>/dev/null)"; then
    break
  fi
  BODY=""
  sleep 2
done

if [ -z "$BODY" ]; then
  echo "!! 服务无响应"
  kubectl --context "$CONTEXT" -n "$NS" get pods,endpoints -l app=api
  exit 1
fi
echo "    $BODY"

# 5. 关键一步:确认回话的是刚部署的那个 commit,而不是上一版残留的 pod。
#    只看 HTTP 200 是不够的 —— 旧 pod 也会回 200。
if [ -n "$EXPECT_SHA" ]; then
  if ! printf '%s' "$BODY" | grep -q "\"git_sha\":\"${EXPECT_SHA}\""; then
    echo "!! git_sha 不匹配:期望 ${EXPECT_SHA}"
    echo "   线上跑的不是本次部署的镜像,判定失败。"
    exit 1
  fi
  echo "    git_sha 校验通过 (${EXPECT_SHA})"
else
  echo "    (未传 expected sha,跳过 git_sha 校验)"
fi

echo "==> 部署成功"
