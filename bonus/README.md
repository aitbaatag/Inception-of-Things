# Bonus · K3d, Argo CD, and Local GitLab

Use an x86-64 Ubuntu 24.04 VM with systemd, internet access, and a regular user with sudo access. Both `wil42/playground` tags target AMD64. On an ARM host, use an emulated x86-64 guest. Because GitLab CE runs inside the cluster, give the VM enough memory and CPU, and expect initial startup to take several minutes. Run the following from the repository root inside the VM.

```bash
./bonus/scripts/install.sh
```

Log out and back in if the installer asks you to reload Docker group membership. Then run:

```bash
docker info
./bonus/scripts/setup.sh
```

> **Note:** If you already created an older `iot-bonus` cluster without the `8888:80@loadbalancer` port mapping, delete it first with `k3d cluster delete iot-bonus` before rerunning `./bonus/scripts/setup.sh`.

## What `setup.sh` sets up

1. Creates (or starts) the K3d cluster `iot-bonus` with host port `8888` mapped to K3d's Traefik load balancer port `80` (`-p "8888:80@loadbalancer"`).
2. Creates the `gitlab`, `argocd`, and `dev` namespaces.
3. Applies [`bonus/confs/gitlab/`](confs/gitlab/) — GitLab CE Deployment, `ClusterIP` Service (`gitlab-service`), and Traefik Ingress (`gitlab.localhost`).
4. Installs Argo CD into `argocd`, enables `server.insecure: "true"` behind Traefik, restarts `argocd-server`, waits for the CRDs, Deployments, StatefulSet, and GitLab to become ready, and applies [`bonus/confs/argocd-ingress.yaml`](confs/argocd-ingress.yaml) (`argocd.localhost`).
5. Ensures the public GitLab repository `root/iot-gitops` exists and seeds [`bonus/confs/workload/`](confs/workload/) (`deployment.yaml`, `service.yaml`, and `ingress.yaml`) onto its `main` branch if `main` does not exist yet (using a temporary bootstrap token that is revoked before the script exits).
6. Applies [`bonus/confs/application.yaml`](confs/application.yaml) so Argo CD watches `http://gitlab-service.gitlab.svc.cluster.local/root/iot-gitops.git` (`main`, path `confs/workload`) and syncs it into `dev`, then waits until the `playground` Application is `Synced` and `Healthy`.

## Verify the cluster

```bash
kubectl config current-context
docker ps
kubectl get nodes
kubectl get ns gitlab argocd dev
kubectl -n argocd get applications,ingress
kubectl -n gitlab get pods,svc,ingress
kubectl -n dev get pods,svc,ingress
kubectl -n dev rollout status deployment/playground
```

The current context should be `k3d-iot-bonus`. `Synced` means the tracked resources in `dev` match GitLab. `Healthy` means they pass Argo CD's health checks.

## Access URLs

Because Traefik Ingress resources are configured on host port `8888`, you can access the app, GitLab, and Argo CD without `kubectl port-forward`:

- **Playground app:** `http://localhost:8888/` (or `http://app.localhost:8888/`)
- **GitLab:** `http://gitlab.localhost:8888/`
  - Username: `root`
  - Initial password: set in [`bonus/confs/gitlab/deployment.yaml`](confs/gitlab/deployment.yaml) (`IoTBonus@2026`)
- **Argo CD UI:** `http://argocd.localhost:8888/`
  - Username: `admin`
  - Initial password:
    ```bash
    kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
    ```

If your host does not resolve `*.localhost` automatically, add `127.0.0.1 app.localhost gitlab.localhost argocd.localhost` to `/etc/hosts` or pass a `Host` header (for example, `curl -H "Host: gitlab.localhost" http://localhost:8888/users/sign_in`). As a fallback for the app, `kubectl -n dev port-forward svc/playground 8888:8888` also works.

## Rehearse the deployment

Check the running `v1` app:

```bash
curl -fsS http://localhost:8888/
```

It should return `{"status":"ok","message":"v1"}`.

In another terminal, watch Argo CD:

```bash
kubectl -n argocd get application playground -w
```

Clone the local GitLab repository, change `wil42/playground:v1` to `wil42/playground:v2` in `confs/workload/deployment.yaml`, commit, and push:

```bash
git clone http://gitlab.localhost:8888/root/iot-gitops.git
cd iot-gitops
sed -i 's|wil42/playground:v1|wil42/playground:v2|' confs/workload/deployment.yaml
git add confs/workload/deployment.yaml
git commit -m "Deploy playground v2"
git push origin main
git rev-parse HEAD
```

When prompted for credentials when pushing, authenticate as `root` with the GitLab password (or a Personal Access Token created in the GitLab UI).

Allow a few minutes for Argo CD to detect the commit and sync automatically. Verify the revision, sync/health status, rollout, image, and response:

```bash
kubectl -n argocd get application playground \
  -o custom-columns='REVISION:.status.sync.revision,SYNC:.status.sync.status,HEALTH:.status.health.status'
kubectl -n dev rollout status deployment/playground
kubectl -n dev get deployment playground \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
curl -fsS http://localhost:8888/
```

The response should now be `{"status":"ok","message":"v2"}`. If the rollout stalls, inspect `kubectl -n argocd describe application playground`, `kubectl -n dev describe pods -l app=playground`, and `kubectl -n dev logs deployment/playground`.

After the rehearsal, revert the commit and push again to confirm `v1` returns:

```bash
git revert HEAD
git push origin main
```

Wait for the revert commit to become `Synced` and `Healthy`, then rerun the rollout, image, and `curl` checks to verify `{"status":"ok","message":"v1"}`.

## Troubleshooting

If initial image pulls or GitLab startup time out, inspect:

```bash
kubectl -n gitlab get pods
kubectl -n gitlab describe pod -l app=gitlab
kubectl -n argocd get pods
kubectl -n argocd describe pod <pod-name>
```

Then rerun `./bonus/scripts/setup.sh` to continue with the existing cluster. Existing commits on `main` in `root/iot-gitops` are preserved on rerun.
