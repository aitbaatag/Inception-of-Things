#!/bin/bash
set -e

echo "Creating swap..."
if ! swapon --show | grep -q /swapfile; then
  dd if=/dev/zero of=/swapfile bs=1M count=1024
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  echo "/swapfile none swap sw 0 0" >> /etc/fstab
fi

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

echo "alias k=kubectl" >>/home/vagrant/.bashrc
echo "[server] Done."
