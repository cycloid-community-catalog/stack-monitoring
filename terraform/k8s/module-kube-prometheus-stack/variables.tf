#
# CYCLOID
#
variable "project" {}
variable "env" {}
variable "organization" {}
variable "component" {}

#
# GENERAL VARIABLES
#

variable "namespace" {}
variable "extra_labels" {
  default = {}
}
variable "disable_component_scraping" {
  default = []
}
variable "stack_monitoring_node_selector" {
  default = {}
}

#
# PROMETHEUS
#
variable "prometheus_install" {
  default = true
}
variable "prometheus_domain_name" {
  default = "prometheus.local"
}
variable "prometheus_basic_auth_username" {
  default = "prometheus"
}
variable "prometheus_basic_auth_password" {
  default = "pwdToChange"
}
variable "prometheus_additional_scrape" {
  default = []
}
variable "prometheus_blackbox_scrape" {
  default = []
}
variable "prometheus_rules_namespaces" {
  default = ".*"
}
variable "prometheus_change_default_rules" {
  default = {}
}
variable "prometheus_default_rules_disabled" {
  default = []
}
variable "prometheus_default_alerts_disabled" {
  default = []
}
variable "prometheus_additional_rules" {
  default = {}
}
variable "enable_prometheus_persistence" {
  default = false
}
variable "prometheus_pvc_size" {
  default = "10"
}
variable "prometheus_data_retention" {
  default = "10d"
}

#
# GRAFANA
#
variable "grafana_install" {
  default = true
}
variable "enable_default_grafana_dashboards" {
  default = true
}
variable "grafana_dashboard_import" {
  default = {}
}
variable "grafana_default_timezone" {
  default = "Europe/Paris"
}
variable "grafana_domain_name" {
  default = "grafana.local"
}
# Gateway API (HTTPRoute) exposure of Grafana instead of the Ingress.
# Empty name = keep the Ingress.
variable "grafana_gateway_name" {
  default = ""
}
variable "grafana_gateway_namespace" {
  default = ""
}
variable "grafana_gateway_section_name" {
  default = ""
}
# Gateway API (HTTPRoute) exposure of Prometheus instead of the Ingress, protected by
# an OIDC SecurityPolicy (Envoy Gateway) instead of basic auth. Empty name = keep the Ingress.
variable "prometheus_gateway_name" {
  default = ""
}
variable "prometheus_gateway_namespace" {
  default = ""
}
variable "prometheus_gateway_section_name" {
  default = ""
}
variable "prometheus_gateway_oidc_issuer" {
  default = "https://sso.cycloid.io/application/o/gateway/"
}
variable "prometheus_gateway_oidc_client_id" {
  default = "gateway"
}
variable "prometheus_gateway_oidc_secret_name" {
  description = "Secret holding the OIDC client secret (key client-secret), in the Prometheus namespace."
  default     = "gateway-oidc-prod"
}
variable "grafana_cms_to_remove" {
  default = []
}
variable "enable_grafana_persistence" {
  default = false
}
variable "grafana_pvc_size" {
  default = "10"
}
variable "grafana_feature_toggles" {
  default = "ssoSettingsApi"
}
# true while moving Grafana from one OAuth provider to another (e.g. Google ->
# authentik generic_oauth): existing users are matched by email instead of the
# previous provider's user id, otherwise their login fails ("user already exists").
variable "grafana_oauth_allow_insecure_email_lookup" {
  type    = bool
  default = false
}
variable "grafana_additional_datasources" {
  default = []
}
variable "grafana_alert_rules" {
  default = {}
}

#
# ALERTMANAGER
#
variable "alertmanager_install" {
  default = true
}
variable "alertmanager_use_external" {
  default = []
}
variable "alertmanager_domain_name" {
  default = "alertmanager.local"
}
variable "alertmanager_config_inhibit_rules" {}
variable "alertmanager_time_intervals" {}
variable "alertmanager_config_route" {}
variable "alertmanager_config_receivers" {
  sensitive = false
}
variable "alertmanager_receivers" {
  description = "Alertmanager receivers (list), replaces alertmanager_config_receivers. Not sensitive: secrets are Cycloid URIs resolved by the pipeline (marking it would hide every plan diff of the chart)."
  type        = any
  default     = []
  nullable    = false
}
variable "enable_alertmanager_persistence" {
  default = false
}
variable "alertmanager_pvc_size" {
  default = "10"
}
variable "alertmanager_data_retention" {
  default = "120h"
}
variable "alertmanager_users" {}
variable "alertmanager_gateway_name" {
  default = ""
}
variable "alertmanager_gateway_namespace" {
  default = ""
}
variable "alertmanager_gateway_section_name" {
  default = ""
}
variable "alertmanager_gateway_keep_ingress" {
  description = "Keep the nginx Ingress next to the HTTPRoute (migration only: test the route, then set false to switch)."
  default     = false
}
variable "alertmanager_gateway_sso" {
  description = "Protect the main route (alertmanager_domain_name, for people) with the Gateway OIDC client (prometheus_gateway_oidc_*) instead of basic auth; the extra routes keep basic auth for Prometheus servers."
  type        = bool
  default     = false
}
variable "alertmanager_gateway_extra_routes" {
  description = "Names of other HTTPRoutes, in the Alertmanager namespace, protected by the same basic auth (e.g. extra hostnames)."
  default     = []
}


locals {

  # grafana
  #https://github.com/grafana/helm-charts/issues/127#issuecomment-776311048
  #issue with import dashboards
  dashboard_default_provider = <<EOL
---
grafana:
  dashboardProviders:
    dashboardproviders.yaml:
      apiVersion: 1
      providers:
        - name: 'default'
          folder: 'Kubernetes'
          options:
            path: /var/lib/grafana/dashboards/default
EOL

  # prometheus
  # issue with no configuration for labels in defaults alerts.
  # so we have to disable the default dashboard to then set it
  default_watchdog_rule_configured = {
    "watchdog.rules" = {
      groups = [
        {
          name = "watchdog.rules"
          rules = [
            {
              alert = "Watchdog"
              annotations = {
                description = "This is an alert meant to ensure that the entire alerting pipeline is functional."
                runbook_url = "https://runbooks.prometheus-operator.dev/runbooks/general/watchdog"
                summary     = "An alert that should always be firing to certify that Alertmanager is working properly."
              }
              expr = "vector(1)"
              labels = {
                receiver = "opsgenie_heartbeat"
                severity = "critical"
              }
            }
          ]
        }
      ]
    }
  }
  name_prefix = "${var.project}-${var.env}-${var.component}"

  default_resource_labels = {
    env          = "${var.env}"
    project      = "${var.project}"
    organization = "${var.organization}"
    customer     = "${var.organization}"
    component    = "${var.component}"
    stack        = "stack-monitoring"
  }
  resource_labels = merge(local.default_resource_labels, var.extra_labels)

  default_alert_labels = {
    env          = "${var.env}"
    project      = "${var.project}"
    organization = "${var.organization}"
    customer     = "${var.organization}"
    component    = "${var.component}"
    receiver     = "on_call"
  }
  alert_labels = merge(local.default_alert_labels, var.extra_labels)

  default_alerts_disabled = concat(["Watchdog"], var.prometheus_default_alerts_disabled)

  default_rules_disabled = concat([], var.prometheus_default_rules_disabled)

  username = var.organization

  alertmanager_users = concat([local.username], var.alertmanager_users)
}
