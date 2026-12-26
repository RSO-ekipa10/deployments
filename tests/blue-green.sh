#!/usr/bin/env bash
# Tries scripts/blue-green.sh on a small service that is right, and on the mistakes it is there for.
# Needs yq 4 and jq.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

cat > "$work/apps.yaml" << 'EOF'
kind: Application
metadata: { name: shop }
spec:
  ignoreDifferences: [{ kind: Service, jsonPointers: [/spec/selector/rollouts-pod-template-hash] }]
  syncPolicy: { syncOptions: [ServerSideApply=true, RespectIgnoreDifferences=true] }
EOF
cat > "$work/shop.yaml" << 'EOF'
kind: Service
metadata: { name: shop }
spec: { selector: { app: shop } }
---
kind: Service
metadata: { name: shop-preview }
spec: { selector: { app: shop } }
---
kind: AnalysisTemplate
metadata: { name: shop-smoke-test }
spec: { metrics: [{ provider: { job: { spec: { command: [wget, "http://shop-preview:8080/health"] } } } }] }
---
kind: Rollout
metadata: { name: shop }
spec:
  revisionHistoryLimit: 0
  selector: { matchLabels: { app: shop } }
  strategy:
    blueGreen: { activeService: shop, previewService: shop-preview, prePromotionAnalysis: { templates: [{ templateName: shop-smoke-test }] } }
EOF

# try <accepted or refused> <what> [<file> <change in yq's words>]
try() {
  local result
  rm -rf "$work/rendered" && mkdir "$work/rendered"
  cp "$work"/*.yaml "$work/rendered"
  if [[ -n "${3:-}" ]]; then yq -i "$4" "$work/rendered/$3.yaml"; fi
  if bash "$root/scripts/blue-green.sh" "$work/rendered" > "$work/output" 2>&1; then result=accepted; else result=refused; fi
  if [[ "$result" == "$1" ]]; then
    echo "$result  $2"
  else
    echo "::error::$2 was $result: $(cat "$work/output")"
    failed=1
  fi
}
strategy='(select(.kind == "Rollout") | .spec.strategy.blueGreen)'
try accepted "a service that is right"
try refused "an application that writes the whole selector" apps 'del(.spec.ignoreDifferences)'
try refused "an application that compares without it but still writes it" apps '.spec.syncPolicy.syncOptions = ["ServerSideApply=true"]'
try refused "no test before the switch" shop "del($strategy.prePromotionAnalysis)"
try refused "a test that is not there" shop "$strategy.prePromotionAnalysis.templates[0].templateName = \"other\""
try refused "a test of the version that has the users" shop '(select(.kind == "AnalysisTemplate") | .spec.metrics[0].provider.job.spec.command[1]) = "http://shop:8080/health"'
try refused "no Service for the new version" shop "del($strategy.previewService)"
try refused "one Service for both" shop "$strategy.previewService = \"shop\""
try refused "a Service of other Pods" shop '(select(.kind == "Service" and .metadata.name == "shop-preview") | .spec.selector.app) = "other"'
try refused "a history that keeps failed versions" shop '(select(.kind == "Rollout") | .spec.revisionHistoryLimit) = 2'
try refused "the history the controller keeps by itself" shop 'del(select(.kind == "Rollout") | .spec.revisionHistoryLimit)'
try accepted "a service without blue/green" shop 'select(.kind != "Rollout")'

exit "$failed"
