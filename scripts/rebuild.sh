#!/usr/bin/env bash
# Rebuild the local notes-app stack on kind:
#   cluster -> ingress-nginx -> Infisical operator -> namespace + Infisical credentials -> Helm release
# App secrets are synced from Infisical (project k8s, env dev) by the Infisical operator.
#
#   scripts/rebuild.sh           create whatever is missing, re-apply everything else (safe to re-run)
#   scripts/rebuild.sh --fresh   delete the kind cluster first (wipes MongoDB data)
#
# Infisical Universal Auth credentials are needed only when the cluster doesn't already have
# the "infisical-credentials" Secret (e.g. after --fresh). Provide them via env vars:
#   INFISICAL_CLIENT_ID=... INFISICAL_CLIENT_SECRET=... scripts/rebuild.sh --fresh
set -euo pipefail

CLUSTER=kind
NAMESPACE=notes
RELEASE=notes-chart
INGRESS_NGINX_VERSION=v1.14.1
INFISICAL_OPERATOR_VERSION=v0.11.19
INFISICAL_CREDENTIALS_SECRET=infisical-credentials
HOST=notes.local

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
K8S="$ROOT/kubernetes"

step() { printf '\n==> %s\n' "$*"; }

for bin in kind kubectl helm docker curl; do
  command -v "$bin" >/dev/null || { echo "missing required tool: $bin" >&2; exit 1; }
done

# Fail before touching anything if a --fresh rebuild would have no Infisical credentials.
if [[ "${1:-}" == "--fresh" && ( -z "${INFISICAL_CLIENT_ID:-}" || -z "${INFISICAL_CLIENT_SECRET:-}" ) ]]; then
  echo "--fresh needs INFISICAL_CLIENT_ID and INFISICAL_CLIENT_SECRET (the new cluster has no credentials Secret)" >&2
  exit 1
fi

if [[ "${1:-}" == "--fresh" ]]; then
  step "Deleting kind cluster '$CLUSTER'"
  kind delete cluster --name "$CLUSTER"
fi

step "Kind cluster"
if kind get clusters 2>/dev/null | grep -qx "$CLUSTER"; then
  echo "cluster '$CLUSTER' already exists, reusing it"
else
  kind create cluster --name "$CLUSTER" --config "$K8S/kind-config.yaml"
fi
kubectl config use-context "kind-$CLUSTER" >/dev/null

step "ingress-nginx $INGRESS_NGINX_VERSION"
kubectl apply -f "https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-$INGRESS_NGINX_VERSION/deploy/static/provider/kind/deploy.yaml"
# Admission jobs are TTL-cleaned after they finish, so on a re-run they may already be gone.
kubectl wait -n ingress-nginx --for=condition=complete job --all --timeout=180s 2>/dev/null || true
kubectl wait -n ingress-nginx --for=condition=ready pod \
  -l app.kubernetes.io/component=controller --timeout=180s

step "Infisical secrets operator $INFISICAL_OPERATOR_VERSION"
helm repo add infisical-helm-charts https://dl.cloudsmith.io/public/infisical/helm-charts/helm/charts/ >/dev/null 2>&1 || true
helm repo update infisical-helm-charts >/dev/null
helm upgrade --install infisical-secrets-operator infisical-helm-charts/secrets-operator \
  --version "$INFISICAL_OPERATOR_VERSION" -n infisical-operator-system --create-namespace --wait

step "Namespace and Infisical credentials"
kubectl apply -f "$K8S/namespace.yml"
if [[ -n "${INFISICAL_CLIENT_ID:-}" && -n "${INFISICAL_CLIENT_SECRET:-}" ]]; then
  kubectl create secret generic "$INFISICAL_CREDENTIALS_SECRET" -n "$NAMESPACE" \
    --from-literal=clientId="$INFISICAL_CLIENT_ID" --from-literal=clientSecret="$INFISICAL_CLIENT_SECRET" \
    --dry-run=client -o yaml | kubectl apply -f -
elif kubectl get secret -n "$NAMESPACE" "$INFISICAL_CREDENTIALS_SECRET" >/dev/null 2>&1; then
  echo "reusing existing Secret $INFISICAL_CREDENTIALS_SECRET"
else
  echo "Secret $INFISICAL_CREDENTIALS_SECRET missing: set INFISICAL_CLIENT_ID and INFISICAL_CLIENT_SECRET" >&2
  exit 1
fi

step "Helm release '$RELEASE' (secrets from Infisical)"
helm upgrade --install "$RELEASE" "$K8S/notes-chart" -n "$NAMESPACE" \
  -f "$K8S/notes-chart/values.prod.yaml" -f "$K8S/notes-chart/values.infisical.yaml" \
  --wait --timeout 5m
kubectl get infisicalsecret -n "$NAMESPACE" \
  -o custom-columns='NAME:.metadata.name,SYNCED:.status.conditions[?(@.type=="secrets.infisical.com/ReadyToSyncSecrets")].status'

kubectl get pods,svc,ingress -n "$NAMESPACE"

step "Smoke test"
grep -qE "^\S+\s+.*\b$HOST\b" /etc/hosts \
  || echo "WARNING: $HOST is not in /etc/hosts; add it with: echo '127.0.0.1 $HOST' | sudo tee -a /etc/hosts"
for path in / /api/readyz; do
  code=$(curl -s -o /dev/null -w '%{http_code}' -H "Host: $HOST" "http://localhost$path" || true)
  echo "http://$HOST$path -> $code"
  [[ "$code" == "200" ]] || { echo "smoke test failed" >&2; exit 1; }
done

echo
echo "Done. App: http://$HOST  (NodePorts: web :30080, api :30086)"
