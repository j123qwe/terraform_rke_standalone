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
}

# Every step below runs on the machine that runs Terraform, which is the node itself.

# Owns the lifetime of the cluster: created before RKE2 is installed, and uninstalls it when destroyed.
# It is separate from the install step because Terraform skips destroy provisioners on a resource whose
# creation failed, and a failed RKE2 install must still be cleaned up.
resource "terraform_data" "node" {
  # Changing any of these rebuilds the cluster.
  triggers_replace = [
    var.node_ip,
    var.cluster_cidr,
    var.service_cidr,
    nonsensitive(sha256(local.pki_script)),
  ]

  provisioner "local-exec" {
    command = "sudo -n bash '${path.module}/scripts/prepare-node.sh' '${var.node_ip}'"
  }

  # Separate from prepare-node.sh because Terraform hides all output of a provisioner that uses sensitive values.
  provisioner "local-exec" {
    command     = "printf '%s\n' \"$PKI_SCRIPT\" | sudo -n bash '${path.module}/scripts/install-cas.sh'"
    environment = { PKI_SCRIPT = local.pki_script }
  }

  provisioner "local-exec" {
    when    = destroy
    command = "sudo -n bash '${path.module}/scripts/uninstall-rke2.sh'"
  }
}

# Installs RKE2, and re-runs in place when the version or configuration changes.
resource "terraform_data" "rke2" {
  triggers_replace = [
    terraform_data.node.id,
    local.rke2_version,
    local.rke2_config,
    filesha256("${path.module}/scripts/install-rke2.sh"),
  ]

  provisioner "local-exec" {
    command     = "printf '%s' \"$RKE2_CONFIG\" | sudo -n bash '${path.module}/scripts/install-rke2.sh' '${local.rke2_version}'"
    environment = { RKE2_CONFIG = local.rke2_config }
  }
}

# Latest kubectl, helm, cilium, k9s, ... on the node. To upgrade them later:
#   terraform apply -replace=terraform_data.tools
resource "terraform_data" "tools" {
  triggers_replace = [
    terraform_data.node.id,
    local.rke2_version,
    filesha256("${path.module}/scripts/install-tools.sh"),
  ]

  provisioner "local-exec" {
    command = "sudo -n bash '${path.module}/scripts/install-tools.sh'"
  }
}
