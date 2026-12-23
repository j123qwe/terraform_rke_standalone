locals {
  nfs_enabled        = var.nfs_server != "" && var.nfs_path != ""
  cloudflare_enabled = nonsensitive(var.cloudflare_api_token != "")
  local_storage_path = var.local_storage_path != "" ? var.local_storage_path : "/opt/local-path-provisioner"

  selfsigned_issuer = "selfsigned"
  acme_issuer       = "letsencrypt-production"
}

# ---------------------------------------------------------------- CNI

resource "helm_release" "cilium" {
  name       = "cilium"
  namespace  = "kube-system"
  repository = "https://helm.cilium.io"
  chart      = "cilium"
  version    = var.cilium_version != "" ? var.cilium_version : null
  timeout    = 900

  values = [yamlencode({
    cluster = { name = var.cluster_name }

    # Cilium replaces kube-proxy, so it must reach the API server without a Service.
    kubeProxyReplacement = true
    k8sServiceHost       = "localhost"
    k8sServicePort       = 6443

    # Use the pod CIDR RKE2 assigns to the node, not Cilium's own 10.0.0.0/8 pool.
    ipam = { mode = "kubernetes" }

    # Lets a LoadBalancer Service use the node's own IP (see Traefik below).
    nodeIPAM = { enabled = true }

    operator          = { replicas = 1, rollOutPods = true }
    rollOutCiliumPods = true
  })]

  depends_on = [terraform_data.rke2]

  lifecycle {
    replace_triggered_by = [terraform_data.node.id]
  }
}

# ---------------------------------------------------------------- ingress

resource "helm_release" "traefik" {
  name             = "traefik"
  namespace        = "traefik"
  create_namespace = true
  repository       = "https://traefik.github.io/charts"
  chart            = "traefik"
  version          = var.traefik_chart_version != "" ? var.traefik_chart_version : null
  timeout          = 600

  values = [yamlencode(merge(
    {
      ingressClass = { enabled = true, isDefaultClass = true }
      service = {
        spec = {
          type = "LoadBalancer"
          # Cilium Node IPAM: the external IP is the node's IP, on TCP 80 and 443.
          loadBalancerClass = "io.cilium/node"
          # Keep the real client IP.
          externalTrafficPolicy = "Local"
        }
      }
    },
    var.traefik_version != "" ? { image = { tag = var.traefik_version } } : {},
  ))]

  depends_on = [helm_release.cilium]

  lifecycle {
    replace_triggered_by = [terraform_data.node.id]
  }
}

# ---------------------------------------------------------------- storage

resource "helm_release" "local_path" {
  name             = "local-path-provisioner"
  namespace        = "local-path-storage"
  create_namespace = true
  repository       = "https://charts.containeroo.ch"
  chart            = "local-path-provisioner"
  version          = var.local_path_chart_version != "" ? var.local_path_chart_version : null
  timeout          = 600

  values = [yamlencode({
    storageClass = {
      name         = "local-path"
      defaultClass = !local.nfs_enabled
    }
    nodePathMap = [{
      node  = "DEFAULT_PATH_FOR_NON_LISTED_NODES"
      paths = [local.local_storage_path]
    }]
  })]

  depends_on = [helm_release.cilium]

  lifecycle {
    replace_triggered_by = [terraform_data.node.id]
  }
}

resource "helm_release" "nfs_csi" {
  name       = "csi-driver-nfs"
  namespace  = "kube-system"
  repository = "https://raw.githubusercontent.com/kubernetes-csi/csi-driver-nfs/master/charts"
  chart      = "csi-driver-nfs"
  version    = var.nfs_csi_version != "" ? var.nfs_csi_version : null
  timeout    = 600

  depends_on = [helm_release.cilium]

  lifecycle {
    replace_triggered_by = [terraform_data.node.id]
  }
}

# StorageClass parameters are immutable, so a changed NFS target replaces the StorageClass (not the driver).
resource "terraform_data" "nfs_target" {
  input = [var.nfs_server, var.nfs_path, var.nfs_mount_options]
}

resource "helm_release" "nfs_storageclass" {
  count = local.nfs_enabled ? 1 : 0

  name      = "nfs-storageclass"
  namespace = "kube-system"
  chart     = "${path.module}/charts/manifests"

  values = [yamlencode({
    manifests = [{
      apiVersion = "storage.k8s.io/v1"
      kind       = "StorageClass"
      metadata = {
        name        = "nfs-csi"
        annotations = { "storageclass.kubernetes.io/is-default-class" = "true" }
      }
      provisioner       = "nfs.csi.k8s.io"
      parameters        = { server = var.nfs_server, share = var.nfs_path }
      reclaimPolicy     = "Delete"
      volumeBindingMode = "Immediate"
      mountOptions      = var.nfs_mount_options
    }]
  })]

  depends_on = [helm_release.nfs_csi]

  lifecycle {
    replace_triggered_by = [terraform_data.node.id, terraform_data.nfs_target]
  }
}

# ---------------------------------------------------------------- certificates

resource "helm_release" "cert_manager" {
  name             = "cert-manager"
  namespace        = "cert-manager"
  create_namespace = true
  chart            = "oci://quay.io/jetstack/charts/cert-manager"
  version          = var.cert_manager_version != "" ? var.cert_manager_version : null
  timeout          = 600

  values = [yamlencode({
    crds = { enabled = true }
    # Issuer for Ingresses that only carry the kubernetes.io/tls-acme annotation.
    ingressShim = {
      defaultIssuerName = local.cloudflare_enabled ? local.acme_issuer : local.selfsigned_issuer
      defaultIssuerKind = "ClusterIssuer"
    }
  })]

  depends_on = [helm_release.cilium]

  lifecycle {
    replace_triggered_by = [terraform_data.node.id]
  }
}

# Custom resources go through a tiny local chart because, unlike kubernetes_manifest, Helm does not need
# the CRDs (or even the cluster) to exist at plan time.
resource "helm_release" "issuer_selfsigned" {
  name      = "issuer-selfsigned"
  namespace = "cert-manager"
  chart     = "${path.module}/charts/manifests"

  values = [yamlencode({
    manifests = [{
      apiVersion = "cert-manager.io/v1"
      kind       = "ClusterIssuer"
      metadata   = { name = local.selfsigned_issuer }
      spec       = { selfSigned = {} }
    }]
  })]

  depends_on = [helm_release.cert_manager]

  lifecycle {
    replace_triggered_by = [terraform_data.node.id]
  }
}

resource "helm_release" "issuer_letsencrypt" {
  count = local.cloudflare_enabled ? 1 : 0

  name      = "issuer-letsencrypt"
  namespace = "cert-manager"
  chart     = "${path.module}/charts/manifests"

  values = [yamlencode({
    manifests = [
      {
        apiVersion = "v1"
        kind       = "Secret"
        metadata   = { name = "cloudflare-api-token", namespace = "cert-manager" }
        stringData = { api-token = var.cloudflare_api_token }
      },
      {
        apiVersion = "cert-manager.io/v1"
        kind       = "ClusterIssuer"
        metadata   = { name = local.acme_issuer }
        spec = {
          acme = merge(
            {
              server              = "https://acme-v02.api.letsencrypt.org/directory"
              privateKeySecretRef = { name = "letsencrypt-production-account" }
              solvers = [{
                dns01 = {
                  cloudflare = {
                    apiTokenSecretRef = { name = "cloudflare-api-token", key = "api-token" }
                  }
                }
              }]
            },
            var.acme_email != "" ? { email = var.acme_email } : {},
          )
        }
      },
    ]
  })]

  depends_on = [helm_release.cert_manager]

  lifecycle {
    replace_triggered_by = [terraform_data.node.id]
  }
}

# ---------------------------------------------------------------- monitoring

resource "helm_release" "victoria_metrics_operator" {
  name             = "victoria-metrics-operator"
  namespace        = "victoria-metrics"
  create_namespace = true
  repository       = "https://victoriametrics.github.io/helm-charts"
  chart            = "victoria-metrics-operator"
  version          = var.victoria_metrics_operator_chart_version != "" ? var.victoria_metrics_operator_chart_version : null
  timeout          = 600

  depends_on = [helm_release.cilium]

  lifecycle {
    replace_triggered_by = [terraform_data.node.id]
  }
}

resource "helm_release" "kubepromstack" {
  count = var.kubepromstack ? 1 : 0

  name             = "kube-prometheus-stack"
  namespace        = "monitoring"
  create_namespace = true
  repository       = "https://prometheus-community.github.io/helm-charts"
  chart            = "kube-prometheus-stack"
  version          = var.kubepromstack_chart_version != "" ? var.kubepromstack_chart_version : null
  timeout          = 900

  # RKE2 binds these to localhost and there is no kube-proxy: scraping them would only raise false alerts.
  values = [yamlencode({
    kubeControllerManager = { enabled = false }
    kubeScheduler         = { enabled = false }
    kubeEtcd              = { enabled = false }
    kubeProxy             = { enabled = false }

    grafana = local.grafana_values
  })]

  depends_on = [
    helm_release.cilium,
    helm_release.redirect_https,
    helm_release.issuer_selfsigned,
    helm_release.grafana_sso_secret,
  ]

  lifecycle {
    replace_triggered_by = [terraform_data.node.id]
  }
}

# Does nothing on create. On destroy it runs just before kube-prometheus-stack is uninstalled; see the script.
resource "terraform_data" "kubepromstack_cleanup" {
  count = var.kubepromstack ? 1 : 0

  input            = merge(local.ssh, { script = local.scripts["remove-prometheus-objects"] })
  triggers_replace = [terraform_data.node.id]

  connection {
    type        = "ssh"
    host        = self.input.host
    user        = self.input.user
    private_key = self.input.key_path != "" ? file(pathexpand(self.input.key_path)) : null
    agent       = self.input.key_path == ""
    timeout     = "2m"
  }

  provisioner "file" {
    when        = destroy
    content     = self.input.script
    destination = ".terraform-rke2/remove-prometheus-objects.sh"
  }

  provisioner "remote-exec" {
    when   = destroy
    inline = ["sudo -n bash .terraform-rke2/remove-prometheus-objects.sh"]
  }

  depends_on = [helm_release.kubepromstack, terraform_data.tools]
}
