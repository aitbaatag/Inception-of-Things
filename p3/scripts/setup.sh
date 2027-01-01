#!/usr/bin/env bash
set -euo pipefail

CLUSTER=iot-p3
ARGOCD_URL=https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
P3_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

k() { kubectl --context "k3d-$CLUSTER" "$@"; }
step() { echo; echo "==> $1"; }

docker info >/dev/null || { echo 'No Docker access. Run install.sh, then log in again.' >&2; exit 1; }

step "Cluster"
if k3d cluster list "$CLUSTER" >/dev/null 2>&1; then
    k3d cluster start "$CLUSTER" --wait
else
    k3d cluster create "$CLUSTER" -p "8888:80@loadbalancer" --wait
fi
k3d kubeconfig merge "$CLUSTER" --kubeconfig-merge-default --kubeconfig-switch-context >/dev/null
k wait --for=condition=Ready node --all --timeout=5m

step "Namespaces"
for ns in argocd dev; do
    k create namespace "$ns" --dry-run=client -o yaml | k apply -f -
done

step "Argo CD"
k -n argocd apply --server-side --force-conflicts -f "$ARGOCD_URL"
k -n argocd patch configmap argocd-cmd-params-cm --type merge \
    -p '{"data":{"server.insecure":"true"}}'
k -n argocd rollout restart deployment/argocd-server
k -n argocd rollout status deployment/argocd-server --timeout=20m
k -n argocd wait --for=condition=Available deployment --all --timeout=20m
k -n argocd rollout status statefulset/argocd-application-controller --timeout=20m

step "Argo CD Ingress"
k apply -f - <<'YAML'
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: argocd
  namespace: argocd
spec:
  ingressClassName: traefik
  rules:
    - host: argocd.localhost
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: argocd-server
                port:
                  number: 80
YAML

step "Application"
k apply -f "$P3_DIR/confs/application.yaml"
k -n argocd wait --for=jsonpath='{.status.sync.status}'=Synced application/playground --timeout=10m
k -n argocd wait --for=jsonpath='{.status.health.status}'=Healthy application/playground --timeout=10m

step "Done"
echo "App:      http://app.localhost:8888"
echo "Argo CD:  http://argocd.localhost:8888"
echo "User:     admin"
echo "Password: $(k -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"
