terraform {
  required_version = ">= 1.9"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
    http = {
      source  = "hashicorp/http"
      version = "~> 3.4"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.5"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }
}

provider "helm" {
  # Keep Terraform away from the user's own `helm repo` list: a stale entry there breaks chart lookups.
  repository_config_path = "${path.root}/.terraform/helm/repositories.yaml"
  repository_cache       = "${path.root}/.terraform/helm/cache"

  kubernetes = {
    host                   = local.api_url
    cluster_ca_certificate = local.server_ca_pem
    client_certificate     = tls_locally_signed_cert.admin.cert_pem
    client_key             = tls_private_key.admin.private_key_pem
  }
}
