################################################################################
# Alertmanager behind the Envoy Gateway: basic auth on its HTTPRoute (route
# created by the chart, alertmanager.route.main) and on the extra routes listed
# in alertmanager_gateway_extra_routes, with the same users and passwords as
# the nginx Ingress (alertmanager_basic_auth_password).
#
# Envoy Gateway only accepts htpasswd SHA1 entries ("{SHA}" + base64 of the
# binary SHA1). Terraform has no base64sha1(): convert sha1() hex to bits, then
# to base64 (160 bits + 2 padding bits = 27 chars + "=").
################################################################################

locals {
  alertmanager_gateway_enabled = var.alertmanager_install && var.alertmanager_gateway_name != ""

  sha_hex2bin = { "0" = "0000", "1" = "0001", "2" = "0010", "3" = "0011", "4" = "0100", "5" = "0101", "6" = "0110", "7" = "0111", "8" = "1000", "9" = "1001", "a" = "1010", "b" = "1011", "c" = "1100", "d" = "1101", "e" = "1110", "f" = "1111" }
  sha_b64     = split("", "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

  alertmanager_sha_bits = local.alertmanager_gateway_enabled ? {
    for user in local.alertmanager_users :
    user => "${join("", [for c in split("", sha1(random_password.alertmanager_basic_auth_password[user].result)) : local.sha_hex2bin[c]])}00"
  } : {}

  alertmanager_htpasswd = join("\n", [
    for user, bits in local.alertmanager_sha_bits :
    "${user}:{SHA}${join("", [for i in range(27) : local.sha_b64[parseint(substr(bits, i * 6, 6), 2)]])}="
  ])
}

resource "kubernetes_secret" "alertmanager_basic_auth_gateway" {
  count = local.alertmanager_gateway_enabled ? 1 : 0

  metadata {
    name      = "alertmanager-basic-auth-${local.name_prefix}-gateway"
    namespace = var.namespace
  }

  data = {
    ".htpasswd" = local.alertmanager_htpasswd
  }
}

# Routes behind basic auth (machines: Prometheus servers sending alerts). With
# alertmanager_gateway_sso, the main route (alertmanager_domain_name, for people)
# moves to the OIDC policy below and only the extra routes keep basic auth.
locals {
  alertmanager_basic_auth_routes = concat(
    var.alertmanager_gateway_sso ? [] : ["kube-prometheus-stack-alertmanager"],
    var.alertmanager_gateway_extra_routes,
  )
}

resource "kubernetes_manifest" "alertmanager_sso" {
  count = local.alertmanager_gateway_enabled && var.alertmanager_gateway_sso ? 1 : 0

  manifest = {
    apiVersion = "gateway.envoyproxy.io/v1alpha1"
    kind       = "SecurityPolicy"
    metadata = {
      name      = "kube-prometheus-stack-alertmanager-sso"
      namespace = var.namespace
    }
    spec = {
      targetRefs = [
        { group = "gateway.networking.k8s.io", kind = "HTTPRoute", name = "kube-prometheus-stack-alertmanager" }
      ]
      oidc = {
        provider     = { issuer = var.prometheus_gateway_oidc_issuer }
        clientID     = var.prometheus_gateway_oidc_client_id
        clientSecret = { name = var.prometheus_gateway_oidc_secret_name }
        scopes       = ["openid", "email", "profile"]
        # not /logout: would shadow an application page
        logoutPath = "/oauth2/logout"
      }
    }
  }
}

resource "kubernetes_manifest" "alertmanager_basic_auth" {
  count = local.alertmanager_gateway_enabled && length(local.alertmanager_basic_auth_routes) > 0 ? 1 : 0

  manifest = {
    apiVersion = "gateway.envoyproxy.io/v1alpha1"
    kind       = "SecurityPolicy"
    metadata = {
      name      = "kube-prometheus-stack-alertmanager"
      namespace = var.namespace
    }
    spec = {
      targetRefs = [
        for name in local.alertmanager_basic_auth_routes :
        { group = "gateway.networking.k8s.io", kind = "HTTPRoute", name = name }
      ]
      basicAuth = {
        users = { name = kubernetes_secret.alertmanager_basic_auth_gateway[0].metadata[0].name }
      }
    }
  }

  # Switching to SSO: the OIDC policy exists before the main route leaves this one,
  # so the route is never served without auth (Envoy Gateway keeps the older policy
  # while both target it, then applies OIDC).
  depends_on = [kubernetes_manifest.alertmanager_sso]
}
