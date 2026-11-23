#!/bin/bash
set -e

echo "[SERVER] Looking for the network interface that holds ${NODE_IP}..."
IFACE=$(ip -o -4 addr show | awk -v ip="$NODE_IP" '$4 ~ "^"ip"/" {print $2}')
echo "[SERVER] Using interface: ${IFACE}"

echo "[server] Disabling firewall..."
systemctl disable --now firewalld 2>/dev/null || true

echo "[server] Installing K3s server on $NODE_IP ..."
curl -sfL https://get.k3s.io | K3S_TOKEN="$K3S_TOKEN" sh -s - server \
  --node-ip "$NODE_IP" \
  --flannel-iface "$IFACE" \
  --advertise-address "$NODE_IP" \
  --write-kubeconfig-mode 644

echo "[server] Waiting for the node to be Ready..."
until /usr/local/bin/kubectl get nodes 2>/dev/null | grep -q " Ready"; do sleep 3; done

echo "[server] Deploying the apps and the Ingress..."
/usr/local/bin/kubectl apply -f /vagrant/confs/
for d in app-one app-two app-three; do
  /usr/local/bin/kubectl rollout status deployment/$d --timeout=300s
done

echo "alias k=kubectl" >>/home/vagrant/.bashrc
echo "[server] Done."
