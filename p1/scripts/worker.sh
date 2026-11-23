#!/bin/bash
set -e

echo "[Worker] Looking for the network interface that holds ${NODE_IP}..."
IFACE=$(ip -o -4 addr show | awk -v ip="$NODE_IP" '$4 ~ "^"ip"/" {print $2}')
echo "[WORKER] Using interface: ${IFACE}"

echo "[worker] Disabling firewall..."
systemctl disable --now firewalld 2>/dev/null || true

echo "[worker] Waiting for the server at $SERVER_IP ..."
until curl -ksf "https://$SERVER_IP:6443/cacerts" >/dev/null; do sleep 3; done

echo "[worker] Installing K3s agent and joining the cluster..."
curl -sfL https://get.k3s.io | K3S_URL="https://$SERVER_IP:6443" K3S_TOKEN="$K3S_TOKEN" sh -s - agent \
  --node-ip "$NODE_IP"

echo "alias k=kubectl" >>/home/vagrant/.bashrc
echo "[worker] Done."
