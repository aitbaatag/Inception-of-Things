#!/usr/bin/env bash
set -euo pipefail

docker_version='5:29.9.3-1~ubuntu.24.04~noble'
containerd_version='2.4.2-4~ubuntu.24.04~noble'
k3d_version='v5.9.0'
kubectl_version='v1.35.11'

if [[ $(uname -s) != Linux || $(uname -m) != x86_64 ]]; then
    echo 'Run this script in a 64-bit x86 Ubuntu 24.04 VM. Both playground tags require AMD64.' >&2
    exit 1
fi

. /etc/os-release
if [[ $ID != ubuntu || $VERSION_ID != 24.04 ]]; then
    echo 'This installer targets Ubuntu 24.04.' >&2
    exit 1
fi

if (( EUID == 0 )); then
    echo 'Run this script as the VM user who will give the defense, with sudo access.' >&2
    exit 1
fi
vm_user=$(id -un)

sudo -v
sudo apt-get update
sudo apt-get install -y --no-install-recommends ca-certificates curl git

downloads=$(mktemp -d)
trap 'rm -rf "$downloads"' EXIT
curl -fsSL --retry 3 --retry-all-errors https://download.docker.com/linux/ubuntu/gpg -o "$downloads/docker.asc"
sudo install -d -m 0755 /etc/apt/keyrings
sudo install -m 0644 "$downloads/docker.asc" /etc/apt/keyrings/docker.asc
sudo tee /etc/apt/sources.list.d/docker.sources >/dev/null <<'SOURCES'
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: noble
Components: stable
Architectures: amd64
Signed-By: /etc/apt/keyrings/docker.asc
SOURCES

sudo apt-get update
sudo apt-get install -y --no-install-recommends     "docker-ce=$docker_version" "docker-ce-cli=$docker_version" "containerd.io=$containerd_version"
sudo systemctl enable --now docker
sudo usermod -aG docker "$vm_user"

k3d_url="https://github.com/k3d-io/k3d/releases/download/$k3d_version"
kubectl_url="https://dl.k8s.io/release/$kubectl_version/bin/linux/amd64"
(
    cd "$downloads"
    curl -fsSL --retry 3 --retry-all-errors "$k3d_url/k3d-linux-amd64" -o k3d-linux-amd64
    curl -fsSL --retry 3 --retry-all-errors "$k3d_url/checksums.txt" -o k3d-checksums.txt
    awk '$2 == "_dist/k3d-linux-amd64" { print $1 "  k3d-linux-amd64" }' k3d-checksums.txt |
        sha256sum --check
    curl -fsSL --retry 3 --retry-all-errors "$kubectl_url/kubectl" -o kubectl
    curl -fsSL --retry 3 --retry-all-errors "$kubectl_url/kubectl.sha256" -o kubectl.sha256
    printf '%s  kubectl\n' "$(cat kubectl.sha256)" | sha256sum --check
    sudo install -m 0755 k3d-linux-amd64 /usr/local/bin/k3d
    sudo install -m 0755 kubectl /usr/local/bin/kubectl
)

sudo -H -u "$vm_user" docker info --format 'Docker server {{.ServerVersion}} on {{.OSType}}/{{.Architecture}}'
k3d version
kubectl version --client
if ! docker info >/dev/null 2>&1; then
    echo 'Log out and back in so your shell picks up the Docker group, then run setup.sh.'
fi
