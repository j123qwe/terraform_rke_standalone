# RKE2 uses CAs it finds on disk at first start instead of generating its own. Creating them here lets
# Terraform issue the admin client certificate itself, so it never has to read RKE2's root-only kubeconfig.

locals {
  cas = {
    "server-ca"         = "rke2-server-ca"
    "client-ca"         = "rke2-client-ca"
    "request-header-ca" = "rke2-request-header-ca"
    "etcd/peer-ca"      = "etcd-peer-ca"
    "etcd/server-ca"    = "etcd-server-ca"
  }

  api_url       = "https://${var.node_ip}:6443"
  server_ca_pem = tls_self_signed_cert.ca["server-ca"].cert_pem

  pki_files = merge(
    { for name, _ in local.cas : "${name}.crt" => tls_self_signed_cert.ca[name].cert_pem },
    { for name, _ in local.cas : "${name}.key" => tls_private_key.ca[name].private_key_pem },
    { "service.key" = tls_private_key.service_account.private_key_pem },
  )

  # A small shell script that writes all the files. install-cas.sh runs it as root.
  pki_script = join("\n", [
    for name, pem in local.pki_files : "cat > \"$TLS_DIR/${name}\" <<'PEM'\n${trimspace(pem)}\nPEM"
  ])
}

resource "tls_private_key" "ca" {
  for_each    = local.cas
  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "tls_self_signed_cert" "ca" {
  for_each              = local.cas
  private_key_pem       = tls_private_key.ca[each.key].private_key_pem
  is_ca_certificate     = true
  set_subject_key_id    = true
  validity_period_hours = 87600
  allowed_uses          = ["cert_signing", "crl_signing", "digital_signature", "key_encipherment"]

  subject {
    common_name = each.value
  }
}

resource "tls_private_key" "service_account" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_private_key" "admin" {
  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "tls_cert_request" "admin" {
  private_key_pem = tls_private_key.admin.private_key_pem

  subject {
    common_name  = "terraform-admin"
    organization = "system:masters"
  }
}

resource "tls_locally_signed_cert" "admin" {
  cert_request_pem      = tls_cert_request.admin.cert_request_pem
  ca_cert_pem           = tls_self_signed_cert.ca["client-ca"].cert_pem
  ca_private_key_pem    = tls_private_key.ca["client-ca"].private_key_pem
  validity_period_hours = 87600
  allowed_uses          = ["client_auth", "digital_signature", "key_encipherment"]
}
