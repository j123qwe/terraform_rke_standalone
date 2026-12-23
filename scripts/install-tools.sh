#!/usr/bin/env bash
# Installs or upgrades Kubernetes utilities to their latest releases in /usr/local/bin. Runs as root.
set -euo pipefail

case "$(uname -m)" in
  x86_64) arch=amd64 alt=x86_64 ;;
  aarch64) arch=arm64 alt=arm64 ;;
  *) echo "ERROR: unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac

if command -v apt-get >/dev/null; then
  export DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1
  apt-get -o DPkg::Lock::Timeout=300 update -qq
  apt-get -o DPkg::Lock::Timeout=300 install -y -qq nfs-common jq curl tar >/dev/null
elif command -v dnf >/dev/null; then
  dnf install -y -q nfs-utils jq curl tar
else
  echo "WARNING: no apt or dnf; install the NFS client tools yourself" >&2
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

fetch() { curl -fsSL --retry 5 --retry-all-errors "$@"; }
# Latest release tag, read from the redirect so the GitHub API rate limit does not apply.
latest() { fetch -o /dev/null -w '%{url_effective}' "https://github.com/$1/releases/latest" | sed 's#.*/##'; }

# get <binary> <url> <checksum-url>: download, verify, unpack if needed, install.
get() {
  local bin=$1 url=$2 sums=$3 file=${2##*/} dir="$work/$1" want
  mkdir "$dir"
  fetch -o "$dir/$file" "$url"
  fetch -o "$dir/sums" "$sums"
  # Either a "<hash>  <file>" list or a bare hash.
  want=$(awk -v f="$file" 'NF==1 {print $1; exit} {n=$2; sub(/^\*/, "", n); sub(/.*\//, "", n)} n==f {print $1; exit}' "$dir/sums")
  [ -n "$want" ] || { echo "ERROR: no checksum for $file" >&2; return 1; }
  echo "$want  $dir/$file" | sha256sum -c --quiet
  case "$file" in *.tar.gz) tar -xzf "$dir/$file" -C "$dir" --no-same-owner ;; esac
  install -m 755 "$(find "$dir" -type f -name "$bin" | head -1)" "/usr/local/bin/$bin"
}

install_kubectl() {
  local v; v=$(fetch https://dl.k8s.io/release/stable.txt)
  local u="https://dl.k8s.io/release/$v/bin/linux/$arch/kubectl"
  get kubectl "$u" "$u.sha256"
}
install_helm() {
  local v; v=$(latest helm/helm)
  local u="https://get.helm.sh/helm-$v-linux-$arch.tar.gz"
  get helm "$u" "$u.sha256sum"
}
install_cilium() {
  local v; v=$(latest cilium/cilium-cli)
  local u="https://github.com/cilium/cilium-cli/releases/download/$v/cilium-linux-$arch.tar.gz"
  get cilium "$u" "$u.sha256sum"
}
install_k9s() {
  local v; v=$(latest derailed/k9s)
  local u="https://github.com/derailed/k9s/releases/download/$v"
  get k9s "$u/k9s_Linux_$arch.tar.gz" "$u/checksums.sha256"
}
install_kubectx() {
  local v; v=$(latest ahmetb/kubectx)
  local u="https://github.com/ahmetb/kubectx/releases/download/$v"
  get kubectx "$u/kubectx_${v}_linux_$alt.tar.gz" "$u/checksums.txt"
  get kubens "$u/kubens_${v}_linux_$alt.tar.gz" "$u/checksums.txt"
}
install_stern() {
  local v; v=$(latest stern/stern)
  local u="https://github.com/stern/stern/releases/download/$v"
  get stern "$u/stern_${v#v}_linux_$arch.tar.gz" "$u/checksums.txt"
}

# Each download runs in its own shell so that one failure is reported without hiding the others.
declare -A pids
for t in kubectl helm cilium k9s kubectx stern; do
  (set -e; "install_$t") &
  pids[$t]=$!
done
failed=()
for t in "${!pids[@]}"; do wait "${pids[$t]}" || failed+=("$t"); done
[ ${#failed[@]} -eq 0 ] || { echo "ERROR: failed to install: ${failed[*]}" >&2; exit 1; }

echo "Installed: kubectl helm cilium k9s kubectx kubens stern"
