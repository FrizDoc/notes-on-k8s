#!/usr/bin/env bash
# Rebuild the local notes-app stack on kind:
#   cluster -> NFS CSI driver + StorageClass -> ingress-nginx -> Infisical operator
#   -> namespace + Infisical credentials -> Helm release (MongoDB replica set) -> smoke test
# App secrets are synced from Infisical (project k8s, env dev) by the Infisical operator.
#
#   scripts/rebuild.sh           create whatever is missing, re-apply everything else (safe to re-run)
#   scripts/rebuild.sh --fresh   delete the kind cluster first. The new cluster starts with an empty
#                                database: old volumes stay on the NFS share (reclaimPolicy: Retain)
#                                but aren't reattached. Restore from a backup archive if you need the data.
#
# Host prerequisite: an NFS server exporting the share named in kubernetes/storage/storage-class.yml
# to the kind Docker network, e.g. in /etc/exports:
#   /srv/nfs/kubedata 172.16.0.0/12(rw,sync,no_subtree_check,no_root_squash)
#
# Infisical must contain every key listed in the README, including MONGO_REPLICA_KEY; without it
# the MongoDB pods can't start and the Helm release times out.
#
# Infisical Universal Auth credentials are needed only when the cluster doesn't already have
# the "infisical-credentials" Secret (e.g. after --fresh). Provide them via env vars:
#   INFISICAL_CLIENT_ID=... INFISICAL_CLIENT_SECRET=... scripts/rebuild.sh --fresh
set -euo pipefail

CLUSTER=kind
NAMESPACE=notes
RELEASE=notes-chart
INGRESS_NGINX_VERSION=v1.14.1
NFS_CSI_VERSION=4.13.6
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

step "NFS CSI driver $NFS_CSI_VERSION and StorageClass"
SC_FILE="$K8S/storage/storage-class.yml"
SC_NAME=$(awk '/^metadata:/{m=1} m && /name:/{print $2; exit}' "$SC_FILE")
NFS_SERVER=$(awk '$1=="server:"{print $2; exit}' "$SC_FILE")
NFS_SHARE=$(awk '$1=="share:"{print $2; exit}' "$SC_FILE")

# The StorageClass points at the host by IP, which must be the kind network's gateway.
KIND_GATEWAYS=$(docker network inspect kind -f '{{range .IPAM.Config}}{{.Gateway}} {{end}}' 2>/dev/null || true)
if [[ " $KIND_GATEWAYS " != *" $NFS_SERVER "* ]]; then
  echo "WARNING: StorageClass server $NFS_SERVER is not the kind network gateway ($KIND_GATEWAYS)." >&2
  echo "         Fix 'server:' in $SC_FILE if the NFS server runs on this host." >&2
fi
# If the NFS server is this host, make sure the share is actually exported.
if [[ " $KIND_GATEWAYS " == *" $NFS_SERVER "* ]] && ! grep -qE "^\s*$NFS_SHARE\s" /etc/exports 2>/dev/null; then
  echo "NFS share $NFS_SHARE is not in /etc/exports. Export it to the kind network, e.g.:" >&2
  echo "  echo '$NFS_SHARE 172.16.0.0/12(rw,sync,no_subtree_check,no_root_squash)' | sudo tee -a /etc/exports" >&2
  echo "  sudo exportfs -ra" >&2
  exit 1
fi

helm repo add csi-driver-nfs https://raw.githubusercontent.com/kubernetes-csi/csi-driver-nfs/master/charts >/dev/null 2>&1 || true
helm repo update csi-driver-nfs >/dev/null
helm upgrade --install csi-driver-nfs csi-driver-nfs/csi-driver-nfs \
  --version "$NFS_CSI_VERSION" -n kube-system --wait

# reclaimPolicy and volumeBindingMode are immutable, so if the file changed them, recreate the
# StorageClass. Existing PVs are unaffected (they keep their own reclaim policy).
if ! kubectl apply -f "$SC_FILE" 2>/dev/null; then
  echo "StorageClass $SC_NAME has immutable changes; recreating it (existing volumes are unaffected)"
  kubectl delete storageclass "$SC_NAME"
  kubectl apply -f "$SC_FILE"
fi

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
# --wait also waits for the hooks, so this returns once the replica set has a primary.
helm upgrade --install "$RELEASE" "$K8S/notes-chart" -n "$NAMESPACE" \
  --wait --timeout 10m
kubectl get infisicalsecret -n "$NAMESPACE" \
  -o custom-columns='NAME:.metadata.name,SYNCED:.status.conditions[?(@.type=="secrets.infisical.com/ReadyToSyncSecrets")].status'

kubectl get pods,svc,ingress -n "$NAMESPACE"

step "MongoDB replica set"
kubectl exec -n "$NAMESPACE" "$RELEASE-mongodb-0" -c mongodb -- sh -c \
  'mongosh --quiet -u "$MONGO_INITDB_ROOT_USERNAME" -p "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin \
     --eval "rs.status().members.forEach(m => print(m.name.split(\".\")[0], m.stateStr))"'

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
