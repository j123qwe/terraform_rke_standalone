#!/usr/bin/env bash
# Installs, reconfigures or upgrades RKE2. Runs as root, safe to re-run.
# Usage: install-rke2.sh <version> <config.yaml   (the RKE2 configuration is read from stdin)
set -euo pipefail

version=$1
config=/etc/rancher/rke2/config.yaml
export KUBECONFIG=/etc/rancher/rke2/rke2.yaml
kubectl=/var/lib/rancher/rke2/bin/kubectl
changed=0

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat >"$work/config.yaml"

installed=$(rke2 --version 2>/dev/null | awk 'NR==1 {print $3}' || true)
if [ "$installed" != "$version" ]; then
  echo "Installing RKE2 $version (currently: ${installed:-none})"
  curl -fsSL --retry 5 --retry-all-errors https://get.rke2.io -o "$work/get-rke2.sh"
  INSTALL_RKE2_METHOD=tar INSTALL_RKE2_TYPE=server INSTALL_RKE2_VERSION="$version" sh "$work/get-rke2.sh"
  changed=1
fi

if ! cmp -s "$work/config.yaml" "$config"; then
  install -m 600 "$work/config.yaml" "$config"
  changed=1
fi

systemctl enable -q rke2-server
if [ "$changed" = 1 ] || ! systemctl is-active -q rke2-server; then
  echo "Starting RKE2 (the first start pulls images and takes a few minutes)"
  if ! systemctl restart rke2-server; then
    journalctl -u rke2-server --no-pager -n 40 >&2
    exit 1
  fi
fi

echo "Waiting for the API server and node registration"
for _ in $(seq 120); do
  if $kubectl get --raw /readyz >/dev/null 2>&1 && [ -n "$($kubectl get nodes -o name 2>/dev/null)" ]; then
    echo "RKE2 $version is up"
    exit 0
  fi
  sleep 3
done
journalctl -u rke2-server --no-pager -n 40 >&2
echo "ERROR: the API server did not become ready" >&2
exit 1
