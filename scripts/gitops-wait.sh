#!/usr/bin/env bash
# Waits until Argo CD has synced hr-api-<env> to local HEAD and the Deployment has rolled out; prints timings.
#   scripts/gitops-wait.sh dev|prod [timeout-seconds]
set -uo pipefail
cd "$(dirname "$0")/.."
env=${1:?dev|prod}; timeout=${2:-300}
case $env in dev) ns=development ;; prod) ns=production ;; esac
app=hr-api-$env; head=$(git rev-parse HEAD); want=$(yq '.image.tag' applications/hr-api/chart/values-$env.yaml)
start=$(date +%s); synced=""
while :; do
  now=$(date +%s); el=$((now-start))
  st=$(kubectl -n gitops get applications.argoproj.io "$app" -o jsonpath='{.status.sync.revision} {.status.sync.status} {.status.health.status}')
  read -r rev sync health <<<"$st"
  if [ -z "$synced" ] && [ "$rev" = "$head" ] && [ "$sync" = Synced ]; then synced=$el; echo "  +${el}s Argo CD synced $app to ${head:0:7}"; fi
  if [ -n "$synced" ]; then
    img=$(kubectl -n $ns get deploy hr-api -o jsonpath='{.spec.template.spec.containers[?(@.name=="api")].image}')
    upd=$(kubectl -n $ns get deploy hr-api -o jsonpath='{.status.updatedReplicas}/{.status.replicas}/{.status.readyReplicas}/{.spec.replicas}')
    IFS=/ read -r u r rd s <<<"$upd"
    if [ "${img##*:}" = "$want" ] && [ "$u" = "$s" ] && [ "$r" = "$s" ] && [ "$rd" = "$s" ] && [ "$health" = Healthy ]; then
      echo "  +${el}s rollout complete: $ns runs hr-api:$want ($rd/$s ready), app $sync/$health"; exit 0
    fi
  fi
  if [ $el -ge "$timeout" ]; then
    echo "  +${el}s TIMEOUT: app $sync/$health rev ${rev:0:7}; pods:"; kubectl -n $ns get pods -l app.kubernetes.io/name=hr-api
    exit 1
  fi
  sleep 3
done
