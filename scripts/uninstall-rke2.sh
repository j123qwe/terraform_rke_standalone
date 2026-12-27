#!/usr/bin/env bash
# Removes RKE2 and what Cilium leaves behind. Runs as root. Keeps local-path volumes and the utilities.
set -euo pipefail

MARKER=/etc/rancher/rke2/.managed-by-terraform
# Outlives the marker, which the RKE2 uninstaller deletes, so that a failed uninstall can be retried.
UNINSTALLING=/var/lib/.rke2-terraform-uninstalling
uninstaller=$(command -v rke2-uninstall.sh || ls /usr/local/bin/rke2-uninstall.sh /opt/rke2/bin/rke2-uninstall.sh 2>/dev/null | head -1 || true)

if [ -n "$uninstaller" ] && [ ! -e "$MARKER" ]; then
  echo "ERROR: RKE2 on this node was not installed by this project; not removing it" >&2
  exit 1
fi

if [ ! -e "$MARKER" ] && [ ! -e "$UNINSTALLING" ]; then
  echo "ERROR: this project did not set up this machine; run terraform destroy on the node itself." >&2
  echo "If RKE2 was already removed from this node by hand, run: terraform state rm terraform_data.node" >&2
  exit 1
fi
touch "$UNINSTALLING"

if [ -n "$uninstaller" ]; then
  systemctl stop rke2-server || true
  killall=$(dirname "$uninstaller")/rke2-killall.sh
  [ ! -x "$killall" ] || "$killall" >/dev/null 2>&1 || true

  # The uninstaller deletes /var/lib/kubelet recursively. A network volume still mounted there would lose its data.
  network_mounts() { awk '$2 ~ "^/var/lib/kubelet/" && $3 ~ /^(nfs|cifs|ceph|fuse)/ {print $2}' /proc/mounts; }
  network_mounts | while read -r m; do timeout 30 umount "$m" || timeout 30 umount -f "$m" || true; done
  if [ -n "$(network_mounts)" ]; then
    echo "ERROR: network volumes are still mounted, refusing to delete /var/lib/kubelet:" >&2
    network_mounts >&2
    exit 1
  fi

  "$uninstaller"
fi

# Cilium's eBPF programs and devices outlive its pods.
rm -rf /sys/fs/bpf/cilium /sys/fs/bpf/tc/globals/cilium_* 2>/dev/null || true
if mountpoint -q /run/cilium/cgroupv2; then umount /run/cilium/cgroupv2 || true; fi
for dev in $(ls /sys/class/net); do
  case "$dev" in
    cilium_* | lxc_health) ip link delete "$dev" 2>/dev/null || true ;;
    *)
      for dir in ingress egress; do
        if tc filter show dev "$dev" "$dir" 2>/dev/null | grep -q cil_; then
          tc filter delete dev "$dev" "$dir" || true
        fi
      done
      ;;
  esac
done
for ipt in iptables ip6tables; do
  if command -v "$ipt-save" >/dev/null && "$ipt-save" 2>/dev/null | grep -q CILIUM; then
    "$ipt-save" | grep -v CILIUM | "$ipt-restore"
  fi
done

# Cilium moves the kernel's "local" rule from priority 0 to 100 and adds its own (tables 2004 and 2005).
for fam in -4 -6; do
  if ip $fam rule show pref 100 2>/dev/null | grep -q 'lookup local'; then
    ip $fam rule show pref 0 | grep -q 'lookup local' || ip $fam rule add pref 0 lookup local
    ip $fam rule delete pref 100 lookup local
  fi
  for table in 2004 2005; do
    while ip $fam rule show | grep -q "lookup $table"; do ip $fam rule delete lookup "$table" || break; done
    ip $fam route flush table "$table" 2>/dev/null || true
  done
done

# Stale container runtime files. Skipped if anything is still mounted there.
grep -q ' /run/k3s/' /proc/mounts || rm -rf /run/k3s
rm -rf /run/cilium /etc/cni/net.d /etc/rancher/rke2 /var/lib/rancher/rke2 /etc/sysctl.d/90-rke2-terraform.conf
rmdir /etc/rancher /var/lib/rancher /opt/cni 2>/dev/null || true
rm -f "$UNINSTALLING"
echo "RKE2 removed"
