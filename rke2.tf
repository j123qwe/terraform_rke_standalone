data "http" "rke2_channels" {
  count = var.rke2_version == "" ? 1 : 0
  url   = "https://update.rke2.io/v1-release/channels"

  lifecycle {
    postcondition {
      condition     = self.status_code == 200
      error_message = "Could not read the RKE2 release channels. Set rke2_version to pin a version instead."
    }
  }
}

locals {
  rke2_version = var.rke2_version != "" ? var.rke2_version : one([
    for c in jsondecode(data.http.rke2_channels[0].response_body).data : c.latest if c.name == var.rke2_channel
  ])

  rke2_config = yamlencode({
    node-ip      = var.node_ip
    tls-san      = distinct(concat([var.node_ip], var.tls_sans))
    cluster-cidr = var.cluster_cidr
    service-cidr = var.service_cidr
    # Cilium and Traefik come from their upstream charts (addons.tf) so their versions can be chosen freely.
    cni                   = "none"
    disable-kube-proxy    = true
    ingress-controller    = "none"
    write-kubeconfig-mode = "0600"
  })

  # Strip CRs so the scripts survive a Windows checkout.
  scripts = {
    for f in ["prepare-node", "install-rke2", "install-tools", "uninstall-rke2", "remove-prometheus-objects"] :
    f => replace(file("${path.module}/scripts/${f}.sh"), "\r", "")
  }

  ssh = {
    host     = var.node_ip
    user     = var.ssh_user
    key_path = var.ssh_private_key_path
  }
}

# Owns the lifetime of the cluster: created before RKE2 is installed, and uninstalls it when destroyed.
# It is separate from the install step because Terraform skips destroy provisioners on a resource whose
# creation failed, and a failed RKE2 install must still be cleaned up.
resource "terraform_data" "node" {
  input = merge(local.ssh, { uninstall_script = local.scripts["uninstall-rke2"] })

  # Changing any of these rebuilds the cluster.
  triggers_replace = [
    var.node_ip,
    var.cluster_cidr,
    var.service_cidr,
    nonsensitive(sha256(local.pki_script)),
  ]

  connection {
    type        = "ssh"
    host        = self.input.host
    user        = self.input.user
    private_key = self.input.key_path != "" ? file(pathexpand(self.input.key_path)) : null
    agent       = self.input.key_path == ""
    timeout     = "2m"
  }

  provisioner "remote-exec" {
    inline = ["mkdir -p -m 700 .terraform-rke2 && chmod 700 .terraform-rke2"]
  }

  provisioner "file" {
    content     = local.pki_script
    destination = ".terraform-rke2/pki.sh"
  }

  provisioner "file" {
    content     = local.scripts["prepare-node"]
    destination = ".terraform-rke2/prepare-node.sh"
  }

  provisioner "remote-exec" {
    inline = ["sudo -n bash .terraform-rke2/prepare-node.sh"]
  }

  provisioner "remote-exec" {
    when   = destroy
    inline = ["mkdir -p -m 700 .terraform-rke2"]
  }

  provisioner "file" {
    when        = destroy
    content     = self.input.uninstall_script
    destination = ".terraform-rke2/uninstall-rke2.sh"
  }

  provisioner "remote-exec" {
    when   = destroy
    inline = ["sudo -n bash .terraform-rke2/uninstall-rke2.sh && rm -rf .terraform-rke2"]
  }
}

# Installs RKE2, and re-runs in place when the version or configuration changes.
resource "terraform_data" "rke2" {
  triggers_replace = [
    terraform_data.node.id,
    local.rke2_version,
    local.rke2_config,
    sha256(local.scripts["install-rke2"]),
  ]

  connection {
    type        = "ssh"
    host        = local.ssh.host
    user        = local.ssh.user
    private_key = local.ssh.key_path != "" ? file(pathexpand(local.ssh.key_path)) : null
    agent       = local.ssh.key_path == ""
    timeout     = "2m"
  }

  provisioner "file" {
    content     = local.rke2_config
    destination = ".terraform-rke2/config.yaml"
  }

  provisioner "file" {
    content     = local.scripts["install-rke2"]
    destination = ".terraform-rke2/install-rke2.sh"
  }

  provisioner "remote-exec" {
    inline = ["sudo -n bash .terraform-rke2/install-rke2.sh '${local.rke2_version}'"]
  }
}

# Latest kubectl, helm, cilium, k9s, ... on the node. To upgrade them later:
#   terraform apply -replace=terraform_data.tools
resource "terraform_data" "tools" {
  triggers_replace = [
    terraform_data.node.id,
    local.rke2_version,
    sha256(local.scripts["install-tools"]),
  ]

  connection {
    type        = "ssh"
    host        = local.ssh.host
    user        = local.ssh.user
    private_key = local.ssh.key_path != "" ? file(pathexpand(local.ssh.key_path)) : null
    agent       = local.ssh.key_path == ""
    timeout     = "2m"
  }

  provisioner "file" {
    content     = local.scripts["install-tools"]
    destination = ".terraform-rke2/install-tools.sh"
  }

  provisioner "remote-exec" {
    inline = ["sudo -n bash .terraform-rke2/install-tools.sh"]
  }
}
