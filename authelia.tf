# Web login for the cluster: a sign-in portal, a Traefik middleware that puts it in front of any Ingress,
# and OpenID Connect single sign-on for Grafana.

locals {
  # nip.io resolves <anything>.<ip>.nip.io to <ip>, so no DNS setup is needed.
  ingress_domain = "${var.node_ip}.nip.io"
  grafana_host   = "grafana.${local.ingress_domain}"
  authelia_host  = "auth.${local.ingress_domain}"

  authelia_grafana_sso = var.authelia && var.kubepromstack
  authelia_password    = var.authelia_password != "" ? var.authelia_password : one(random_password.authelia_user[*].result)

  # Shared by the Grafana and Authelia Ingresses. The common name avoids a certificate with an empty issuer,
  # which some clients reject.
  ingress_annotations = {
    for host in [local.grafana_host, local.authelia_host] : host => {
      "cert-manager.io/cluster-issuer"                   = local.selfsigned_issuer
      "cert-manager.io/common-name"                      = host
      "traefik.ingress.kubernetes.io/router.middlewares" = "traefik-redirect-https@kubernetescrd"
    }
  }

  authelia_secrets = var.authelia ? {
    "identity_validation.reset_password.jwt.hmac.key" = random_password.authelia["jwt"].result
    "session.encryption.key"                          = random_password.authelia["session"].result
    "storage.encryption.key"                          = random_password.authelia["storage"].result
    "identity_providers.oidc.hmac.key"                = random_password.authelia["oidc"].result
    "oidc.jwk.pem"                                    = tls_private_key.authelia_oidc[0].private_key_pem
    "oidc.grafana.hash"                               = random_password.authelia["grafana"].bcrypt_hash
    "users_database.yml" = yamlencode({
      users = {
        (var.authelia_user) = {
          displayname = var.authelia_user
          password    = terraform_data.authelia_password_hash[0].output
          email       = "${var.authelia_user}@${local.ingress_domain}"
          groups      = ["admins"]
        }
      }
    })
  } : {}
}

resource "random_password" "authelia" {
  for_each = var.authelia ? toset(["jwt", "session", "storage", "oidc", "grafana"]) : toset([])

  length  = 64
  special = false
}

resource "random_password" "authelia_user" {
  count = var.authelia ? 1 : 0

  length  = 20
  special = false
}

resource "tls_private_key" "authelia_oidc" {
  count = var.authelia ? 1 : 0

  algorithm = "RSA"
  rsa_bits  = 2048
}

# bcrypt() returns a new hash on every run, so keep the first one until the password changes.
resource "terraform_data" "authelia_password_hash" {
  count = var.authelia ? 1 : 0

  input            = bcrypt(local.authelia_password)
  triggers_replace = sha256(local.authelia_password)

  lifecycle {
    ignore_changes = [input]
  }
}

resource "helm_release" "redirect_https" {
  count = var.authelia || var.kubepromstack ? 1 : 0

  name      = "redirect-https"
  namespace = "traefik"
  chart     = "${path.module}/charts/manifests"

  values = [yamlencode({
    manifests = [{
      apiVersion = "traefik.io/v1alpha1"
      kind       = "Middleware"
      metadata   = { name = "redirect-https", namespace = "traefik" }
      spec       = { redirectScheme = { scheme = "https", permanent = true } }
    }]
  })]

  depends_on = [helm_release.traefik]

  lifecycle {
    replace_triggered_by = [terraform_data.node.id]
  }
}

# Secrets live in their own release so that plans for the Authelia release itself stay readable.
resource "helm_release" "authelia_config" {
  count = var.authelia ? 1 : 0

  name             = "authelia-config"
  namespace        = "authelia"
  create_namespace = true
  chart            = "${path.module}/charts/manifests"

  values = [yamlencode({
    manifests = [
      {
        apiVersion = "v1"
        kind       = "Secret"
        metadata   = { name = "authelia-config", namespace = "authelia" }
        stringData = local.authelia_secrets
      },
      {
        apiVersion = "traefik.io/v1alpha1"
        kind       = "Middleware"
        metadata   = { name = "forward-auth", namespace = "authelia" }
        spec = {
          forwardAuth = {
            address             = "http://authelia.authelia.svc.cluster.local/api/authz/forward-auth"
            trustForwardHeader  = true
            authResponseHeaders = ["Remote-User", "Remote-Groups", "Remote-Name", "Remote-Email"]
          }
        }
      },
    ]
  })]

  depends_on = [helm_release.traefik]

  lifecycle {
    replace_triggered_by = [terraform_data.node.id]
  }
}

resource "helm_release" "authelia" {
  count = var.authelia ? 1 : 0

  name       = "authelia"
  namespace  = "authelia"
  repository = "https://charts.authelia.com"
  chart      = "authelia"
  version    = var.authelia_chart_version != "" ? var.authelia_chart_version : null
  timeout    = 600

  values = [yamlencode({
    pod = {
      kind     = "Deployment"
      replicas = 1
      # SQLite allows only one writer.
      strategy    = { type = "Recreate" }
      annotations = { "checksum/config" = nonsensitive(sha256(jsonencode(local.authelia_secrets))) }
    }

    ingress = {
      enabled     = true
      className   = "traefik"
      annotations = local.ingress_annotations[local.authelia_host]
      tls         = { enabled = true, secret = "authelia-tls" }
    }

    secret = {
      existingSecret = "authelia-config"
      # The line above only mounts the keys the chart knows about. This mounts all of them.
      additionalSecrets = { authelia-config = {} }
    }

    # SQLite does not work reliably over NFS, so this always uses local storage.
    persistence = { enabled = true, storageClass = "local-path", size = "1Gi" }

    configMap = {
      session        = { cookies = [{ domain = local.ingress_domain, subdomain = "auth" }] }
      access_control = { default_policy = var.authelia_policy }
      storage        = { local = { enabled = true } }
      # Without a mail server, one-time codes are written to a file in the pod.
      notifier = { filesystem = { enabled = true } }

      # Terraform owns the user file, so it cannot be changed from the portal.
      authentication_backend = {
        file            = { enabled = true, path = "/secrets/authelia-config/users_database.yml" }
        password_reset  = { disable = true }
        password_change = { disable = true }
      }

      identity_providers = {
        oidc = {
          enabled = local.authelia_grafana_sso
          # Grafana reads these from the ID token, where Authelia no longer puts them by default.
          claims_policies = { grafana = { id_token = ["email", "name", "groups", "preferred_username"] } }
          jwks            = [{ key_id = "main", key = { path = "/secrets/authelia-config/oidc.jwk.pem" } }]
          clients = [{
            client_id             = "grafana"
            client_name           = "Grafana"
            client_secret         = { path = "/secrets/authelia-config/oidc.grafana.hash" }
            redirect_uris         = ["https://${local.grafana_host}/login/generic_oauth"]
            scopes                = ["openid", "profile", "email", "groups"]
            claims_policy         = "grafana"
            authorization_policy  = var.authelia_policy
            consent_mode          = "implicit"
            require_pkce          = true
            pkce_challenge_method = "S256"
          }]
        }
      }
    }
  })]

  depends_on = [
    helm_release.authelia_config,
    helm_release.redirect_https,
    helm_release.local_path,
    helm_release.issuer_selfsigned,
  ]

  lifecycle {
    replace_triggered_by = [terraform_data.node.id]
  }
}

resource "helm_release" "grafana_sso_secret" {
  count = local.authelia_grafana_sso ? 1 : 0

  name             = "grafana-sso-secret"
  namespace        = "monitoring"
  create_namespace = true
  chart            = "${path.module}/charts/manifests"

  values = [yamlencode({
    manifests = [{
      apiVersion = "v1"
      kind       = "Secret"
      metadata   = { name = "grafana-sso", namespace = "monitoring" }
      stringData = { GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET = random_password.authelia["grafana"].result }
    }]
  })]

  depends_on = [helm_release.cilium]

  lifecycle {
    replace_triggered_by = [terraform_data.node.id]
  }
}

locals {
  grafana_values = merge(
    {
      ingress = {
        enabled          = true
        ingressClassName = "traefik"
        annotations      = local.ingress_annotations[local.grafana_host]
        hosts            = [local.grafana_host]
        tls              = [{ secretName = "grafana-tls", hosts = [local.grafana_host] }]
      }
      "grafana.ini" = merge(
        { server = { domain = local.grafana_host, root_url = "https://${local.grafana_host}" } },
        local.authelia_grafana_sso ? {
          "auth.generic_oauth" = {
            enabled              = true
            name                 = "Authelia"
            icon                 = "signin"
            client_id            = "grafana"
            scopes               = "openid profile email groups"
            empty_scopes         = false
            auth_url             = "https://${local.authelia_host}/api/oidc/authorization"
            token_url            = "https://${local.authelia_host}/api/oidc/token"
            api_url              = "https://${local.authelia_host}/api/oidc/userinfo"
            login_attribute_path = "preferred_username"
            name_attribute_path  = "name"
            role_attribute_path  = "contains(groups[], 'admins') && 'Admin' || 'Viewer'"
            use_pkce             = true
            auth_style           = "InHeader"
            # Authelia's certificate is self-signed. These calls never leave the node.
            tls_skip_verify_insecure = true
          }
        } : {},
      )
    },
    local.authelia_grafana_sso ? { envFromSecret = "grafana-sso" } : {},
    # Restarts Grafana when the client secret changes.
    local.authelia_grafana_sso ? {
      podAnnotations = { "checksum/sso" = nonsensitive(sha256(random_password.authelia["grafana"].result)) }
    } : {},
  )
}
