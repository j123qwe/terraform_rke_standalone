locals {
  generated_dir = "${path.root}/generated/${var.cluster_name}"

  kubeconfig = yamlencode({
    apiVersion      = "v1"
    kind            = "Config"
    current-context = var.cluster_name
    clusters = [{
      name    = var.cluster_name
      cluster = { server = local.api_url, certificate-authority-data = base64encode(local.server_ca_pem) }
    }]
    users = [{
      name = var.cluster_name
      user = {
        client-certificate-data = base64encode(tls_locally_signed_cert.admin.cert_pem)
        client-key-data         = base64encode(tls_private_key.admin.private_key_pem)
      }
    }]
    contexts = [{
      name    = var.cluster_name
      context = { cluster = var.cluster_name, user = var.cluster_name }
    }]
  })

  generated_files = {
    "kubeconfig.yaml" = local.kubeconfig
    "ca.crt"          = local.server_ca_pem
    "client.crt"      = tls_locally_signed_cert.admin.cert_pem
    "client.key"      = tls_private_key.admin.private_key_pem
  }
}

resource "local_sensitive_file" "generated" {
  for_each             = toset(["kubeconfig.yaml", "ca.crt", "client.crt", "client.key"])
  filename             = "${local.generated_dir}/${each.key}"
  content              = local.generated_files[each.key]
  file_permission      = "0600"
  directory_permission = "0700"
}

# Adds (and on destroy removes) only this cluster's entries, so other clusters in the file are untouched.
# Plain kubectl calls joined with && run the same under cmd.exe and sh.
resource "terraform_data" "kubectl_context" {
  count = var.kubeconfig_path != "" ? 1 : 0

  input = {
    name       = var.cluster_name
    kubeconfig = pathexpand(var.kubeconfig_path)
  }

  triggers_replace = [
    var.cluster_name,
    var.kubeconfig_path,
    local.api_url,
    nonsensitive(sha256(local.kubeconfig)),
  ]

  provisioner "local-exec" {
    command = join(" && ", [
      "kubectl config --kubeconfig=\"${self.input.kubeconfig}\" set-cluster ${self.input.name} --server=${local.api_url} --certificate-authority=\"${local.generated_dir}/ca.crt\" --embed-certs=true",
      "kubectl config --kubeconfig=\"${self.input.kubeconfig}\" set-credentials ${self.input.name} --client-certificate=\"${local.generated_dir}/client.crt\" --client-key=\"${local.generated_dir}/client.key\" --embed-certs=true",
      "kubectl config --kubeconfig=\"${self.input.kubeconfig}\" set-context ${self.input.name} --cluster=${self.input.name} --user=${self.input.name}",
      "kubectl config --kubeconfig=\"${self.input.kubeconfig}\" use-context ${self.input.name}",
    ])
  }

  provisioner "local-exec" {
    when       = destroy
    on_failure = continue
    command    = "kubectl config --kubeconfig=\"${self.input.kubeconfig}\" delete-context ${self.input.name}"
  }

  provisioner "local-exec" {
    when       = destroy
    on_failure = continue
    command    = "kubectl config --kubeconfig=\"${self.input.kubeconfig}\" delete-cluster ${self.input.name}"
  }

  provisioner "local-exec" {
    when       = destroy
    on_failure = continue
    command    = "kubectl config --kubeconfig=\"${self.input.kubeconfig}\" delete-user ${self.input.name}"
  }

  # tools: provides kubectl when Terraform runs on the node itself.
  depends_on = [local_sensitive_file.generated, terraform_data.tools, terraform_data.rke2]
}
