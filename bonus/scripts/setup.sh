#!/usr/bin/env bash
set -euo pipefail

cluster='iot-bonus'
context="k3d-$cluster"
argocd_manifest='https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml'
bonus_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

if ! docker info >/dev/null; then
    echo 'Run install.sh and start a fresh login session with access to Docker.' >&2
    exit 1
fi

clusters=$(k3d cluster list --no-headers)
if awk -v name="$cluster" '$1 == name { found=1 } END { exit !found }' <<<"$clusters"; then
    k3d cluster start "$cluster" --wait --timeout 10m
    k3d kubeconfig merge "$cluster" --kubeconfig-merge-default --kubeconfig-switch-context >/dev/null
else
    k3d cluster create "$cluster" --servers 1 --agents 0 -p "8888:80@loadbalancer" --wait --timeout 10m
fi

if [[ $(kubectl config current-context) != "$context" ]]; then
    echo "Expected current kubeconfig context $context." >&2
    exit 1
fi

kube=(kubectl --context "$context" --request-timeout=90s)
"${kube[@]}" wait --for=condition=Ready "node/$context-server-0" --timeout=10m
"${kube[@]}" get nodes

for namespace in gitlab argocd dev; do
    "${kube[@]}" create namespace "$namespace" --dry-run=client -o yaml | "${kube[@]}" apply -f -
done

"${kube[@]}" apply -f "$bonus_dir/confs/gitlab/"
"${kube[@]}" -n argocd apply --server-side --force-conflicts -f "$argocd_manifest"

"${kube[@]}" -n argocd patch configmap argocd-cmd-params-cm --type merge \
    -p '{"data":{"server.insecure":"true"}}'
"${kube[@]}" -n argocd rollout restart deployment/argocd-server
"${kube[@]}" -n argocd rollout status deployment/argocd-server --timeout=20m

"${kube[@]}" wait --for=condition=Established crd/applications.argoproj.io --timeout=2m
"${kube[@]}" -n argocd wait --for=condition=Available deployment --all --timeout=20m
"${kube[@]}" -n argocd rollout status statefulset/argocd-application-controller --timeout=20m
"${kube[@]}" -n gitlab wait --for=condition=Available deployment/gitlab --timeout=20m
"${kube[@]}" apply -f "$bonus_dir/confs/argocd-ingress.yaml"

tmp_dir=$(mktemp -d)
pf_pid=''
pat_created=0

cleanup() {
    if [[ -n "$pf_pid" ]]; then
        kill "$pf_pid" >/dev/null 2>&1 || true
        wait "$pf_pid" >/dev/null 2>&1 || true
    fi
    if ((pat_created == 1)); then
        "${kube[@]}" -n gitlab exec deploy/gitlab -- gitlab-rails runner \
            'user = User.find_by(username: "root"); user&.personal_access_tokens&.where(name: "iot-bonus-bootstrap")&.destroy_all' \
            >/dev/null 2>&1 || true
    fi
    rm -rf "$tmp_dir"
}
trap cleanup EXIT

echo 'Ensuring public GitLab project root/iot-gitops and bootstrap token...'
runner_out=$("${kube[@]}" -n gitlab exec -i deploy/gitlab -- gitlab-rails runner - <<'RUBY'
user = User.find_by!(username: "root")
project = Project.find_by_full_path("root/iot-gitops")
unless project
  project = Projects::CreateService.new(
    user,
    name: "iot-gitops",
    path: "iot-gitops",
    namespace_id: user.namespace_id,
    visibility_level: Gitlab::VisibilityLevel::PUBLIC,
    initialize_with_readme: false
  ).execute
  raise "Failed to create project: #{project.errors.full_messages.join(', ')}" unless project.persisted?
end
if project.visibility_level != Gitlab::VisibilityLevel::PUBLIC
  project.update!(visibility_level: Gitlab::VisibilityLevel::PUBLIC)
end
user.personal_access_tokens.where(name: "iot-bonus-bootstrap").destroy_all
pat = user.personal_access_tokens.create!(
  name: "iot-bonus-bootstrap",
  scopes: %w[api read_repository write_repository],
  expires_at: 1.day.from_now.to_date
)
puts "IOT_TOKEN=#{pat.token}"
RUBY
)
gitlab_token=$(sed -n 's/^IOT_TOKEN=//p' <<<"$runner_out" | tail -n 1)
if [[ -z "$gitlab_token" ]]; then
    echo 'Failed to obtain bootstrap token from GitLab.' >&2
    exit 1
fi
pat_created=1

cat >"$tmp_dir/git-askpass.sh" <<'ASKPASS'
#!/usr/bin/env bash
case "$1" in
    *Username*) printf '%s\n' 'oauth2' ;;
    *Password*) printf '%s\n' "$GITLAB_BOOTSTRAP_TOKEN" ;;
esac
ASKPASS
chmod 0700 "$tmp_dir/git-askpass.sh"

pf_port=18080
"${kube[@]}" -n gitlab port-forward --address 127.0.0.1 svc/gitlab-service "${pf_port}:80" >"$tmp_dir/pf.log" 2>&1 &
pf_pid=$!

for _ in $(seq 1 30); do
    if curl -fsS "http://127.0.0.1:${pf_port}/users/sign_in" >/dev/null 2>&1; then
        break
    fi
    sleep 1
done
if ! curl -fsS "http://127.0.0.1:${pf_port}/users/sign_in" >/dev/null 2>&1; then
    echo 'Timed out waiting for GitLab port-forward.' >&2
    cat "$tmp_dir/pf.log" >&2 || true
    exit 1
fi

git_remote="http://127.0.0.1:${pf_port}/root/iot-gitops.git"
if ! GIT_ASKPASS="$tmp_dir/git-askpass.sh" GIT_TERMINAL_PROMPT=0 GITLAB_BOOTSTRAP_TOKEN="$gitlab_token" \
    git ls-remote --exit-code --heads "$git_remote" main >/dev/null 2>&1; then
    echo 'Seeding confs/workload/ into root/iot-gitops (branch main)...'
    repo_dir="$tmp_dir/iot-gitops"
    git -C "$tmp_dir" init -b main iot-gitops >/dev/null
    mkdir -p "$repo_dir/confs/workload"
    cp -a "$bonus_dir/confs/workload/." "$repo_dir/confs/workload/"
    git -C "$repo_dir" config user.name 'IoT Bonus Setup'
    git -C "$repo_dir" config user.email 'setup@iot-bonus.local'
    git -C "$repo_dir" add confs/workload
    git -C "$repo_dir" commit -m 'Seed playground workload manifests' >/dev/null
    git -C "$repo_dir" remote add origin "$git_remote"
    GIT_ASKPASS="$tmp_dir/git-askpass.sh" GIT_TERMINAL_PROMPT=0 GITLAB_BOOTSTRAP_TOKEN="$gitlab_token" \
        git -C "$repo_dir" push -u origin main
else
    echo 'GitLab repo root/iot-gitops already has branch main; leaving existing history intact.'
fi

"${kube[@]}" apply -f "$bonus_dir/confs/application.yaml"
"${kube[@]}" -n argocd wait --for=jsonpath='{.status.sync.status}'=Synced application/playground --timeout=10m
"${kube[@]}" -n argocd wait --for=jsonpath='{.status.health.status}'=Healthy application/playground --timeout=10m
"${kube[@]}" -n argocd get application playground

echo
echo 'App URL:       http://localhost:8888/ (or http://app.localhost:8888/)'
echo 'GitLab URL:    http://gitlab.localhost:8888/ (user: root)'
echo 'Argo CD URL:   http://argocd.localhost:8888/ (user: admin)'
echo "Password: $(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"
