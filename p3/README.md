# Part 3 · K3d and Argo CD

Use an x86-64 Ubuntu 24.04 VM with systemd, internet access, and a regular user with sudo access. Both `wil42/playground` tags target AMD64. On an ARM host, use an emulated x86-64 guest. Part 3 requires no Vagrant setup. Run the following from the submission repository inside the VM.

```bash
./p3/scripts/install.sh
```

Log out and back in if the installer asks you to reload Docker group membership. Then run:

```bash
docker info
./p3/scripts/setup.sh
kubectl config current-context
docker ps
kubectl get nodes
kubectl get ns argocd dev
kubectl -n argocd get applications
kubectl -n dev get pods
kubectl -n dev rollout status deployment/playground
```

The current context should be `k3d-iot-p3`. K3d uses Docker containers to run the K3s Kubernetes node and its API proxy. Argo CD runs in `argocd` and reconciles the Deployment and Service in `dev` from the public repository's `main` branch under `p3/confs/workload`. The Deployment controls the image and rollout. The Service selects the ready Pods on port 8888. `Synced` means the tracked resources match Git. `Healthy` means they pass Argo CD's health checks.

Initial image downloads can take several minutes, especially on an emulated VM. If setup times out, inspect `kubectl -n argocd get pods` and `kubectl -n argocd describe pod <pod-name>`, then rerun `./p3/scripts/setup.sh` to continue with the existing cluster.

## Rehearse the deployment

The cluster maps host port 8888 to the K3d load balancer's port 80. Traefik then routes requests through the `playground` Ingress to the Service on port 8888, so no port-forward is needed:

```bash
kubectl -n dev get ingress playground
```

In a VM terminal, run `curl -fsS http://localhost:8888/` and show `{"status":"ok","message":"v1"}`. Keep `kubectl -n argocd get application playground -w` visible during the push.

In an authenticated checkout of the [public GitOps repository](https://github.com/Madmohammed22/kait-baa-iot-gitops) on `main`, change the image in `p3/confs/workload/deployment.yaml` from `wil42/playground:v1` to `wil42/playground:v2`. Commit and push:

```bash
git add p3/confs/workload/deployment.yaml
git commit -m "Deploy playground v2"
git push origin main
git rev-parse HEAD
```

Allow a few minutes for Argo CD to discover the commit and sync automatically. Verify the Application revision matches the commit above, sync and health are `Synced` and `Healthy`, and the Deployment uses `wil42/playground:v2`:

```bash
kubectl -n argocd get application playground \
  -o custom-columns='REVISION:.status.sync.revision,SYNC:.status.sync.status,HEALTH:.status.health.status'
kubectl -n dev rollout status deployment/playground
kubectl -n dev get deployment playground \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
curl -fsS http://localhost:8888/
```

The response should now be `{"status":"ok","message":"v2"}`. If the rollout stalls, inspect `kubectl -n argocd describe application playground`, `kubectl -n dev describe pods -l app=playground`, and `kubectl -n dev logs deployment/playground`.

After the rehearsal, run `git revert HEAD` in the public checkout with the demo commit at `HEAD`, then `git push origin main`. Wait for the revert commit to be `Synced` and `Healthy`, and run the rollout, image, and curl checks again to confirm `v1` is live.
