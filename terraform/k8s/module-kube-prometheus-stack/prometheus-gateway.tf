################################################################################
# Prometheus behind the Envoy Gateway: authentik OIDC sign-in on its HTTPRoute
# (route created by the chart, prometheus.route.main), instead of basic auth.
################################################################################

resource "kubernetes_manifest" "prometheus_sso" {
  count = var.prometheus_install && var.prometheus_gateway_name != "" ? 1 : 0

  manifest = {
    apiVersion = "gateway.envoyproxy.io/v1alpha1"
    kind       = "SecurityPolicy"
    metadata = {
      name      = "kube-prometheus-stack-prometheus"
      namespace = var.namespace
    }
    spec = {
      targetRefs = [
        { group = "gateway.networking.k8s.io", kind = "HTTPRoute", name = "kube-prometheus-stack-prometheus" }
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
