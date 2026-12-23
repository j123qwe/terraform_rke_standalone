#!/usr/bin/env bash
# Deletes the kube-prometheus-stack's own Prometheus and Alertmanager while their operator is still running.
# The operator puts a finalizer on them, and Helm would remove the operator first and then wait forever.
set -uo pipefail

k() { kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml --request-timeout=60s -n monitoring "$@"; }
types=prometheuses.monitoring.coreos.com,alertmanagers.monitoring.coreos.com

k delete "$types" -l release=kube-prometheus-stack --ignore-not-found --timeout=45s && exit 0

# The operator is already gone: clear the finalizers ourselves.
k get "$types" -l release=kube-prometheus-stack -o name | while read -r object; do
  k patch "$object" --type=merge -p '{"metadata":{"finalizers":null}}'
done
