output "kubectl_context" {
  description = "Context name for kubectl."
  value       = var.cluster_name
}

output "kubeconfig_file" {
  description = "Standalone kubeconfig for this cluster."
  value       = abspath("${local.generated_dir}/kubeconfig.yaml")
}

output "ingress_ip" {
  description = "Point DNS here. Traefik listens on TCP 80 and 443."
  value       = var.node_ip
}

output "default_storage_class" {
  value = local.nfs_enabled ? "nfs-csi" : "local-path"
}

output "cluster_issuers" {
  value = concat([local.selfsigned_issuer], local.cloudflare_enabled ? [local.acme_issuer] : [])
}

output "versions" {
  description = "Installed versions. Copy these into terraform.tfvars to pin them."
  value = merge(
    {
      rke2_version                            = local.rke2_version
      cilium_version                          = helm_release.cilium.version
      traefik_version                         = var.traefik_version != "" ? var.traefik_version : helm_release.traefik.metadata.app_version
      traefik_chart_version                   = helm_release.traefik.version
      cert_manager_version                    = helm_release.cert_manager.version
      nfs_csi_version                         = helm_release.nfs_csi.version
      local_path_chart_version                = helm_release.local_path.version
      victoria_metrics_operator_chart_version = helm_release.victoria_metrics_operator.version
    },
    var.kubepromstack ? { kubepromstack_chart_version = helm_release.kubepromstack[0].version } : {},
    var.authelia ? { authelia_chart_version = helm_release.authelia[0].version } : {},
  )
}

output "grafana_url" {
  value = var.kubepromstack ? "https://${local.grafana_host}" : null
}

output "authelia_url" {
  value = var.authelia ? "https://${local.authelia_host}" : null
}

output "authelia_user" {
  value = var.authelia ? var.authelia_user : null
}

output "authelia_password" {
  description = "Show it with: terraform output -raw authelia_password; echo"
  value       = var.authelia ? local.authelia_password : null
  sensitive   = true
}
