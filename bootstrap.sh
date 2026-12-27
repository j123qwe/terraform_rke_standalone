#!/usr/bin/env bash
# Prepares the node to run this project: installs the latest Terraform.
set -euo pipefail

case "$(uname -m)" in x86_64) arch=amd64 ;; aarch64) arch=arm64 ;; *) echo "unsupported CPU" >&2; exit 1 ;; esac

if command -v apt-get >/dev/null; then
  sudo apt-get -o DPkg::Lock::Timeout=300 update -qq
  sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 apt-get -o DPkg::Lock::Timeout=300 install -y -qq curl unzip >/dev/null
fi

v=$(curl -fsSL -o /dev/null -w '%{url_effective}' https://github.com/hashicorp/terraform/releases/latest | sed 's#.*/v##')
if [ "$(terraform version 2>/dev/null | awk 'NR==1 {print $2}')" != "v$v" ]; then
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  zip="terraform_${v}_linux_$arch.zip"
  (
    cd "$work"
    curl -fsSLO "https://releases.hashicorp.com/terraform/$v/$zip"
    curl -fsSL "https://releases.hashicorp.com/terraform/$v/terraform_${v}_SHA256SUMS" | grep " $zip\$" | sha256sum -c --quiet
    unzip -q "$zip" terraform
  )
  sudo install -m 755 "$work/terraform" /usr/local/bin/terraform
fi
terraform version | head -1
