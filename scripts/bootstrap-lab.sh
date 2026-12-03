#!/usr/bin/env bash
# 从零搭出本地 CI/CD 实验环境：本地 registry（相当于 ACR）+ kind 集群（相当于 AKS）。
#
#   ./scripts/bootstrap-lab.sh            # 幂等：已存在就复用
#   RECREATE=1 ./scripts/bootstrap-lab.sh # 删掉集群重建
#
# 跑完之后：
#   宿主机 push → localhost:5001/ci-cd-test:<tag>
#   集群内 pull → 同一个字符串（靠 containerd mirror）
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

CLUSTER="${KIND_CLUSTER:-ci-cd-test}"
CONTEXT="kind-${CLUSTER}"
REG_NAME="${REG_NAME:-registry}"
# macOS 的 ControlCenter(AirPlay) 占用 5000，所以宿主机侧用 5001。
REG_HOST_PORT="${REG_HOST_PORT:-5001}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "==> 1/5 本地 registry（ACR 的替代品）"
if [ "$(docker inspect -f '{{.State.Running}}' "$REG_NAME" 2>/dev/null || echo false)" != "true" ]; then
  docker rm -f "$REG_NAME" >/dev/null 2>&1 || true
  docker run -d --restart=always -p "127.0.0.1:${REG_HOST_PORT}:5000" \
    --name "$REG_NAME" registry:2 >/dev/null
  echo "    已启动 ${REG_NAME} → localhost:${REG_HOST_PORT}"
else
  echo "    已在运行，复用"
fi

echo "==> 2/5 kind 集群（AKS 的替代品）"
if [ "${RECREATE:-0}" = "1" ]; then
  kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
fi
if kind get clusters 2>/dev/null | grep -qx "$CLUSTER"; then
  echo "    已存在，复用（要重建用 RECREATE=1）"
else
  kind create cluster --config "${ROOT}/kind/cluster.yaml"
fi

echo "==> 3/5 把 registry 接进 kind 网络"
# 节点靠 docker 内置 DNS 用 "registry" 这个名字找到它。
if ! docker inspect -f '{{json .NetworkSettings.Networks}}' "$REG_NAME" | grep -q '"kind"'; then
  docker network connect kind "$REG_NAME"
  echo "    已连接"
else
  echo "    已连接，跳过"
fi

echo "==> 4/5 在每个节点写 containerd mirror"
# 这是让"一个镜像字符串两处可用"成立的关键：节点看到 localhost:5001
# 就去 http://registry:5000 拉，而不是去真的 localhost（节点自己的 loopback）。
for node in $(kind get nodes --name "$CLUSTER"); do
  docker exec "$node" mkdir -p "/etc/containerd/certs.d/localhost:${REG_HOST_PORT}"
  docker exec -i "$node" cp /dev/stdin \
    "/etc/containerd/certs.d/localhost:${REG_HOST_PORT}/hosts.toml" <<TOML
server = "http://${REG_NAME}:5000"

[host."http://${REG_NAME}:5000"]
  capabilities = ["pull", "resolve"]
TOML
  echo "    ${node} ✓"
done

echo "==> 5/5 记录 registry 位置（KEP-1755 约定，给工具读）"
kubectl --context "$CONTEXT" apply -f - >/dev/null <<YAML
apiVersion: v1
kind: ConfigMap
metadata:
  name: local-registry-hosting
  namespace: kube-public
data:
  localRegistryHosting.v1: |
    host: "localhost:${REG_HOST_PORT}"
    help: "https://kind.sigs.k8s.io/docs/user/local-registry/"
YAML

echo
echo "==> 自检"
curl -fsS --max-time 5 "http://localhost:${REG_HOST_PORT}/v2/_catalog" >/dev/null \
  && echo "    registry 宿主机可达 ✓" || { echo "    !! registry 不可达"; exit 1; }
# 刚建好的集群 CNI 还在起,节点会短暂 NotReady —— 真的等它就绪,
# 否则后面的 apply/rollout 会以各种奇怪的方式失败。
if kubectl --context "$CONTEXT" wait --for=condition=Ready nodes --all --timeout=120s >/dev/null 2>&1; then
  kubectl --context "$CONTEXT" get nodes --no-headers | awk '{print "    节点 "$1" "$2" ✓"}'
else
  echo "    !! 节点未在 120s 内就绪"
  kubectl --context "$CONTEXT" get nodes
  exit 1
fi
echo
echo "环境就绪。镜像地址用：localhost:${REG_HOST_PORT}/ci-cd-test:<tag>"
