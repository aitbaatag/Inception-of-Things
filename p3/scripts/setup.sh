#!/usr/bin/env bash
set -euo pipefail

cluster='iot-p3'
context="k3d-$cluster"
k3s_image='rancher/k3s:v1.35.10-k3s1'
argocd_version='v3.6.3'
argocd_manifest="https://raw.githubusercontent.com/argoproj/argo-cd/$argocd_version/manifests/install.yaml"
p3_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

if ! docker info >/dev/null; then
    echo 'Run install.sh and start a fresh login session with access to Docker.' >&2
    exit 1
fi

clusters=$(k3d cluster list --no-headers)
if awk -v name="$cluster" '$1 == name { found=1 } END { exit !found }' <<<"$clusters"; then
    k3d cluster start "$cluster" --wait --timeout 10m
    k3d kubeconfig merge "$cluster" --kubeconfig-merge-default --kubeconfig-switch-context >/dev/null
else
    k3d cluster create "$cluster" --servers 1 --agents 0 --image "$k3s_image" --wait --timeout 10m
fi

if [[ $(kubectl config current-context) != "$context" ]]; then
    echo "Expected current kubeconfig context $context." >&2
    exit 1
fi

kube=(kubectl --context "$context" --request-timeout=90s)
"${kube[@]}" wait --for=condition=Ready "node/$context-server-0" --timeout=10m
"${kube[@]}" get nodes
for namespace in argocd dev; do
    "${kube[@]}" create namespace "$namespace" --dry-run=client -o yaml | "${kube[@]}" apply -f -
done

"${kube[@]}" -n argocd apply --server-side --force-conflicts -f "$argocd_manifest"
"${kube[@]}" wait --for=condition=Established crd/applications.argoproj.io --timeout=2m
"${kube[@]}" -n argocd wait --for=condition=Available deployment --all --timeout=20m
"${kube[@]}" -n argocd rollout status statefulset/argocd-application-controller --timeout=20m

"${kube[@]}" apply -f "$p3_dir/confs/application.yaml"
"${kube[@]}" -n argocd wait --for=jsonpath='{.status.sync.status}'=Synced application/playground --timeout=10m
"${kube[@]}" -n argocd wait --for=jsonpath='{.status.health.status}'=Healthy application/playground --timeout=10m
"${kube[@]}" -n dev rollout status deployment/playground --timeout=10m
"${kube[@]}" -n argocd get application playground
