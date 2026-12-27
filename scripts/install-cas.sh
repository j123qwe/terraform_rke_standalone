#!/usr/bin/env bash
# Puts the cluster CAs in place. Reads the script that writes them (pki.tf) from stdin, so the keys never
# touch a temporary file. Runs as root, after prepare-node.sh and before RKE2 is installed.
set -euo pipefail

export TLS_DIR=/var/lib/rancher/rke2/server/tls

# A cluster that has already started keeps its CAs.
if [ -d /var/lib/rancher/rke2/server/db ]; then
  cat >/dev/null
  exit 0
fi

install -d -m 700 "$TLS_DIR" "$TLS_DIR/etcd"
umask 077
bash -euo pipefail -s
