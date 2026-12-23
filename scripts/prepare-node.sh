#!/usr/bin/env bash
# Checks the node, then puts the cluster CAs in place. Runs as root, before RKE2 is installed.
set -euo pipefail
cd "$(dirname "$0")"

MARKER=/etc/rancher/rke2/.managed-by-terraform
MIN_FREE_GB=10
export TLS_DIR=/var/lib/rancher/rke2/server/tls

die() { echo "ERROR: $*" >&2; exit 1; }

command -v systemctl >/dev/null || die "systemd is required"
case "$(uname -m)" in x86_64 | aarch64) ;; *) die "unsupported CPU architecture $(uname -m)" ;; esac

if [ ! -e "$MARKER" ]; then
  # Never adopt or overwrite a cluster this project did not create.
  for path in /etc/rancher/rke2 /var/lib/rancher/rke2 /etc/rancher/k3s /var/lib/rancher/k3s /etc/kubernetes/manifests; do
    if [ -d "$path" ] && [ -n "$(ls -A "$path")" ]; then
      die "$path already exists: this node seems to have another Kubernetes installation"
    fi
  done
  for port in 80 443 6443 9345 10250; do
    [ -z "$(ss -Hltn "sport = :$port")" ] || die "TCP port $port is already in use: $(ss -Hltnp "sport = :$port")"
  done

  # Images and binaries need about this much; when the disk fills up, Kubernetes evicts pods at random.
  disk=/var/lib/rancher
  while [ ! -d "$disk" ]; do disk=$(dirname "$disk"); done
  free_gb=$(($(df -Pk "$disk" | awk 'NR==2 {print $4}') / 1024 / 1024))
  [ "$free_gb" -ge "$MIN_FREE_GB" ] || die "$disk has ${free_gb} GB free, at least $MIN_FREE_GB GB is needed"
fi

for fw in ufw firewalld; do
  if systemctl is-active --quiet "$fw" && { [ "$fw" != ufw ] || ufw status | grep -q "Status: active"; }; then
    echo "WARNING: $fw is active and can block pod traffic; RKE2 recommends disabling it"
  fi
done

mkdir -p /etc/rancher/rke2
touch "$MARKER"

if [ ! -d /var/lib/rancher/rke2/server/db ]; then
  install -d -m 700 "$TLS_DIR" "$TLS_DIR/etcd"
  (umask 077 && bash ./pki.sh)
fi
rm -f ./pki.sh

# Ubuntu's inotify defaults are too low for a node running monitoring and many controllers.
cat >/etc/sysctl.d/90-rke2-terraform.conf <<'CONF'
fs.inotify.max_user_instances = 8192
fs.inotify.max_user_watches = 524288
CONF
sysctl -q -p /etc/sysctl.d/90-rke2-terraform.conf
echo "Node is ready for RKE2"
