# Every optional string defaults to "". Empty, commented out and null all mean "use the default / latest".

# ---------------------------------------------------------------- node access

variable "node_ip" {
  description = "IPv4 address of the node. Used for SSH, the Kubernetes API and ingress on ports 80/443."
  type        = string

  validation {
    condition     = can(cidrnetmask("${var.node_ip}/32"))
    error_message = "node_ip must be an IPv4 address."
  }
}

variable "ssh_user" {
  description = "SSH user on the node. Needs passwordless sudo."
  type        = string
  default     = "ubuntu"
  nullable    = false
}

variable "ssh_private_key_path" {
  description = "Unencrypted private key for SSH. Set to \"\" to use the SSH agent instead."
  type        = string
  default     = "~/.ssh/id_ed25519"
  nullable    = false
}

# ---------------------------------------------------------------- cluster

variable "cluster_name" {
  description = "Cluster name, also used as the kubectl context name."
  type        = string
  default     = "rke2"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$", var.cluster_name))
    error_message = "cluster_name must be 1-32 lowercase letters, digits or dashes, and start and end with a letter or digit."
  }
}

variable "rke2_version" {
  description = "RKE2 version, e.g. v1.37.4+rke2r1. Empty = newest release in rke2_channel."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.rke2_version == "" || can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+\\+rke2r[0-9]+$", var.rke2_version))
    error_message = "rke2_version must look like v1.37.4+rke2r1."
  }
}

variable "rke2_channel" {
  description = "RKE2 release channel used when rke2_version is empty: latest, stable, or a minor such as v1.37."
  type        = string
  default     = "latest"
  nullable    = false
}

variable "cluster_cidr" {
  description = "Pod network. Must not overlap your LAN. Changing it rebuilds the cluster."
  type        = string
  default     = "10.42.0.0/16"
  nullable    = false
}

variable "service_cidr" {
  description = "Service network. Must not overlap your LAN. Changing it rebuilds the cluster."
  type        = string
  default     = "10.43.0.0/16"
  nullable    = false
}

variable "tls_sans" {
  description = "Extra DNS names or IPs for the API server certificate."
  type        = list(string)
  default     = []
  nullable    = false
}

variable "kubeconfig_path" {
  description = "Kubeconfig on the machine running Terraform that gets the new context merged in. Empty = leave it alone."
  type        = string
  default     = "~/.kube/config"
  nullable    = false
}

# ---------------------------------------------------------------- component versions (empty = latest)

variable "cilium_version" {
  description = "Cilium version (chart and app share one number), e.g. 1.20.6."
  type        = string
  default     = ""
  nullable    = false
}

variable "traefik_version" {
  description = "Traefik version (image tag), e.g. v3.8.2. Empty = the version the chart ships."
  type        = string
  default     = ""
  nullable    = false
}

variable "traefik_chart_version" {
  description = "Traefik Helm chart version, e.g. 43.3.1."
  type        = string
  default     = ""
  nullable    = false
}

variable "cert_manager_version" {
  description = "cert-manager version, e.g. v1.22.0."
  type        = string
  default     = ""
  nullable    = false
}

variable "nfs_csi_version" {
  description = "csi-driver-nfs chart version, e.g. 4.13.6."
  type        = string
  default     = ""
  nullable    = false
}

variable "local_path_chart_version" {
  description = "local-path-provisioner chart version, e.g. 0.0.40."
  type        = string
  default     = ""
  nullable    = false
}

variable "victoria_metrics_operator_chart_version" {
  description = "victoria-metrics-operator chart version, e.g. 0.69.0."
  type        = string
  default     = ""
  nullable    = false
}

variable "kubepromstack_chart_version" {
  description = "kube-prometheus-stack chart version, e.g. 96.9.3."
  type        = string
  default     = ""
  nullable    = false
}

# ---------------------------------------------------------------- storage

variable "nfs_server" {
  description = "NFS server. With nfs_path set, creates the default StorageClass \"nfs-csi\"."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = (var.nfs_server == "") == (var.nfs_path == "")
    error_message = "Set both nfs_server and nfs_path, or neither."
  }
}

variable "nfs_path" {
  description = "Exported path on the NFS server. Each volume gets its own subdirectory."
  type        = string
  default     = ""
  nullable    = false
}

variable "nfs_mount_options" {
  description = "Mount options for NFS volumes, e.g. [\"nfsvers=4.1\"]. Empty = let client and server negotiate."
  type        = list(string)
  default     = []
  nullable    = false
}

variable "local_storage_path" {
  description = "Directory on the node for the local-path StorageClass. Empty = /opt/local-path-provisioner."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.local_storage_path == "" || can(regex("^/[^/]", var.local_storage_path))
    error_message = "local_storage_path must be an absolute path other than /."
  }
}

# ---------------------------------------------------------------- certificates

variable "cloudflare_api_token" {
  description = "Cloudflare API token (Zone:Read + DNS:Edit). When set, creates the letsencrypt-production ClusterIssuer."
  type        = string
  default     = ""
  nullable    = false
  sensitive   = true
}

variable "acme_email" {
  description = "Optional contact address for the Let's Encrypt account."
  type        = string
  default     = ""
  nullable    = false
}

# ---------------------------------------------------------------- monitoring

variable "kubepromstack" {
  description = "Install kube-prometheus-stack (Prometheus, Alertmanager, Grafana)."
  type        = bool
  default     = false
  nullable    = false
}

# ---------------------------------------------------------------- login portal

variable "authelia" {
  description = "Install Authelia, a login portal at https://auth.<node_ip>.nip.io. Also signs in to Grafana when kubepromstack is true."
  type        = bool
  default     = false
  nullable    = false
}

variable "authelia_user" {
  description = "Name of the Authelia user. Not \"admin\": Grafana's built-in account already has that name."
  type        = string
  default     = "operator"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9._-]{0,62}$", var.authelia_user)) && var.authelia_user != "admin"
    error_message = "authelia_user must be lowercase letters, digits, dots, dashes or underscores, and not \"admin\"."
  }
}

variable "authelia_password" {
  description = "Password of the Authelia user. Empty = generate one; see `terraform output -raw authelia_password; echo`."
  type        = string
  default     = ""
  nullable    = false
  sensitive   = true

  validation {
    condition     = var.authelia_password == "" || (length(var.authelia_password) >= 8 && length(base64encode(var.authelia_password)) <= 96)
    error_message = "authelia_password must be at least 8 characters and at most 72 bytes."
  }
}

variable "authelia_policy" {
  description = "one_factor (password) or two_factor (password plus authenticator app or security key)."
  type        = string
  default     = "one_factor"
  nullable    = false

  validation {
    condition     = contains(["one_factor", "two_factor"], var.authelia_policy)
    error_message = "authelia_policy must be one_factor or two_factor."
  }
}

variable "authelia_chart_version" {
  description = "Authelia Helm chart version, e.g. 0.11.23."
  type        = string
  default     = ""
  nullable    = false
}
