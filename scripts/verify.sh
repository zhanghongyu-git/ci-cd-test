#!/usr/bin/env bash
# 手工验证整条流水线的状态。只读,不改任何东西。
#
#   ./scripts/verify.sh
#
# 核心判断:本地 HEAD 的 commit,是否就是集群里正在服务请求的那个 commit。
# 这一条成立,意味着中间每一环(测试→构建→推送→拉取→滚动→就绪)都成功了。
set -uo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

REPO="${REPO:-zhanghongyu-git/ci-cd-test}"
CONTEXT="kind-${KIND_CLUSTER:-ci-cd-test}"
NS="ci-cd-test"
REG="localhost:5001"
URL="http://localhost:30080"

FAIL=0
ok()   { printf "  \033[32m✓\033[0m %s\n" "$1"; }
bad()  { printf "  \033[31m✗\033[0m %s\n" "$1"; FAIL=1; }
warn() { printf "  \033[33m!\033[0m %s\n" "$1"; }

echo "── 基础设施 ──"
docker info >/dev/null 2>&1 && ok "Docker daemon 在运行" || bad "Docker daemon 不可用"
curl -fsS --max-time 5 "http://${REG}/v2/_catalog" >/dev/null 2>&1 \
  && ok "registry 可达 (${REG})" || bad "registry 不可达 (${REG})"
NODE_STATUS="$(kubectl --context "$CONTEXT" get nodes --no-headers 2>/dev/null | awk '{print $2}' | head -1)"
[ "$NODE_STATUS" = "Ready" ] && ok "kind 节点 Ready" || bad "kind 节点状态: ${NODE_STATUS:-无法连接}"
if pgrep -f 'Runner.Listener' >/dev/null 2>&1; then
  ok "自托管 runner 在监听"
else
  warn "runner 未运行 —— 新的 push 会排队等待,不会报错"
fi

echo
echo "── 代码版本 ──"
HEAD_SHA="$(git rev-parse --short=7 HEAD 2>/dev/null)"
REMOTE_SHA="$(git ls-remote origin refs/heads/main 2>/dev/null | cut -c1-7)"
echo "  本地 HEAD:   ${HEAD_SHA}"
echo "  远端 main:   ${REMOTE_SHA:-取不到}"
[ -n "$(git status --porcelain 2>/dev/null)" ] && warn "工作区有未提交改动" || ok "工作区干净"
if [ "$HEAD_SHA" = "$REMOTE_SHA" ]; then
  ok "本地与远端一致"
else
  warn "本地与远端不一致 —— 下面的流水线结果可能对应另一个 commit"
fi

echo
echo "── GitHub 流水线 ──"
RUNS_URL="https://api.github.com/repos/${REPO}/actions/runs?per_page=1"
RUN_ID="$(curl -fsS --max-time 10 -H 'Accept: application/vnd.github+json' "$RUNS_URL" 2>/dev/null \
  | python3 -c '
import json, sys
try:
    runs = json.load(sys.stdin)["workflow_runs"]
except Exception:
    sys.exit(0)
if not runs:
    sys.exit(0)
r = runs[0]
num, st, cc = r["run_number"], r["status"], r["conclusion"]
sha = r["head_sha"][:7]
sys.stderr.write("  最近一次: #%s  %s/%s  sha=%s\n" % (num, st, cc, sha))
print(r["id"])
')"

if [ -z "$RUN_ID" ]; then
  bad "取不到流水线状态(网络、仓库权限,或还没有任何运行)"
else
  JOBS_URL="https://api.github.com/repos/${REPO}/actions/runs/${RUN_ID}/jobs"
  JOBS="$(curl -fsS --max-time 10 -H 'Accept: application/vnd.github+json' "$JOBS_URL" 2>/dev/null \
    | python3 -c '
import json, sys
try:
    jobs = json.load(sys.stdin).get("jobs", [])
except Exception:
    sys.exit(0)
mark = {"success": "ok", "failure": "bad", "skipped": "skip"}
for j in jobs:
    print("%s\t%s\t%s" % (mark.get(j["conclusion"], "warn"), j["name"], j["conclusion"]))
')"
  if [ -z "$JOBS" ]; then
    warn "取不到 job 明细"
  else
    while IFS=$'\t' read -r kind name concl; do
      [ -z "$name" ] && continue
      case "$kind" in
        ok)   ok "$name: $concl" ;;
        bad)  bad "$name: $concl" ;;
        skip) printf "  - %s: %s\n" "$name" "$concl" ;;
        *)    warn "$name: ${concl:-进行中}" ;;
      esac
    done <<< "$JOBS"
  fi
fi

echo
echo "── 本地 registry 内容 ──"
TAGS="$(curl -fsS --max-time 5 "http://${REG}/v2/ci-cd-test/tags/list" 2>/dev/null)"
echo "  ${TAGS:-（空或不可达）}"
printf '%s' "$TAGS" | grep -q "sha-${HEAD_SHA}" \
  && ok "HEAD 对应的镜像已在 registry (sha-${HEAD_SHA})" \
  || bad "registry 里没有 sha-${HEAD_SHA} —— 构建或推送没成功"

echo
echo "── 集群实际状态 ──"
DEPLOYED="$(kubectl --context "$CONTEXT" -n "$NS" get deploy api \
  -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null)"
echo "  Deployment 声明的镜像: ${DEPLOYED:-取不到}"
READY="$(kubectl --context "$CONTEXT" -n "$NS" get deploy api \
  -o jsonpath='{.status.readyReplicas}/{.spec.replicas}' 2>/dev/null)"
echo "  就绪副本: ${READY:-取不到}"
case "$DEPLOYED" in
  *"sha-${HEAD_SHA}") ok "声明的镜像 = HEAD" ;;
  *) bad "声明的镜像 ≠ HEAD(${HEAD_SHA})" ;;
esac

echo
echo "── 服务实际回应(最关键的一条)──"
BODY="$(curl -fsS --connect-timeout 2 --max-time 5 "${URL}/healthz" 2>/dev/null)"
if [ -z "$BODY" ]; then
  bad "${URL}/healthz 无响应"
else
  echo "  ${BODY}"
  printf '%s' "$BODY" | grep -q "\"git_sha\":\"${HEAD_SHA}\"" \
    && ok "正在服务请求的就是 HEAD(${HEAD_SHA})" \
    || bad "服务回报的 commit 不是 HEAD —— 跑的是旧版本"
fi
# 顺手验证业务接口真的能用,而不只是健康检查通
ADD="$(curl -fsS --max-time 5 "${URL}/add?a=1.5&b=2" 2>/dev/null)"
printf '%s' "$ADD" | grep -q '"sum":3.5' && ok "/add 返回正确 (${ADD})" || bad "/add 异常: ${ADD:-无响应}"

echo
if [ "$FAIL" = "0" ]; then
  printf "\033[32m全部通过\033[0m：HEAD(%s) 已构建、已入库、已部署、正在服务。\n" "$HEAD_SHA"
else
  printf "\033[31m有检查未通过\033[0m（见上方 ✗）。\n"
fi
exit "$FAIL"
