#!/usr/bin/env bash
# Prepares a Linux machine to run this project: installs the latest Terraform.
#
#   ./bootstrap.sh              Terraform only (the node is another machine)
#   ./bootstrap.sh --self-ssh   also let this user SSH to this machine (the node is this machine)
set -euo pipefail

case "$(uname -m)" in x86_64) arch=amd64 ;; aarch64) arch=arm64 ;; *) echo "unsupported CPU" >&2; exit 1 ;; esac

if command -v apt-get >/dev/null; then
  sudo apt-get -o DPkg::Lock::Timeout=300 update -qq
  sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 apt-get -o DPkg::Lock::Timeout=300 install -y -qq curl unzip openssh-client >/dev/null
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

if [ "${1:-}" = "--self-ssh" ]; then
  key=~/.ssh/id_ed25519
  mkdir -p -m 700 ~/.ssh
  [ -f "$key" ] || ssh-keygen -q -t ed25519 -N '' -f "$key" -C "terraform-rke2@$(hostname)"
  touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys
  grep -qxF "$(cat "$key.pub")" ~/.ssh/authorized_keys || cat "$key.pub" >>~/.ssh/authorized_keys
  echo "This user can now SSH to this machine with $key"
fi
