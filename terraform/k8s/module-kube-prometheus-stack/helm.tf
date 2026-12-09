################################################################################
# Helm-release: kube-prometheus-stack
# CHART: https://github.com/prometheus-community/helm-charts/blob/main/charts/kube-prometheus-stack
# VALUES: https://raw.githubusercontent.com/prometheus-community/helm-charts/main/charts/kube-prometheus-stack/values.yaml
# UPGRADE: https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack#upgrading-an-existing-release-to-a-new-major-version
# NOTE! The value specification follows the order of the values.yaml to be more easy to follow the params setup and add new ones
################################################################################

# non string or boolean values cannot be set as value in helm
# https://github.com/hashicorp/terraform-provider-helm/issues/669
# all the map variables need to apply this little trick
locals {
  # general variables
  global_helm_vars = {
    #commonLabels = local.resource_labels
    prometheusOperator = {
      nodeSelector = var.stack_monitoring_node_selector
    }
  }

  prometheus_helm_vars = {
    customRules                  = var.prometheus_change_default_rules
    additionalPrometheusRulesMap = merge(var.prometheus_additional_rules, local.default_watchdog_rule_configured)
    prometheus = {
      prometheusSpec = {
        # The Prometheus pod takes its node selector from prometheusSpec.
        nodeSelector            = var.stack_monitoring_node_selector
        additionalScrapeConfigs = concat(var.prometheus_additional_scrape, var.prometheus_blackbox_scrape)
        alertingEndpoints       = var.alertmanager_use_external
        externalLabels          = local.alert_labels
        scrapeInterval          = "30s"
        evaluationInterval : "30s"
        storageSpec = var.enable_prometheus_persistence ? {
          volumeClaimTemplate = {
            spec = {
              resources = {
                requests = {
                  storage = "${var.prometheus_pvc_size}Gi"
                }
              }
              accessModes = ["ReadWriteOnce"]
            }
          }
        } : {}
      }
    }
  }

  # alertmanager
  alertmanager_helm_vars = {
    alertmanager = {
      config = {
        route          = var.alertmanager_config_route
        inhibit_rules  = var.alertmanager_config_inhibit_rules
        time_intervals = var.alertmanager_time_intervals
      }
      templateFiles = local.default_alertmanager_template
      alertmanagerSpec = {
        # The Alertmanager pod takes its node selector from alertmanagerSpec.
        nodeSelector = var.stack_monitoring_node_selector
        storage = var.enable_alertmanager_persistence ? {
          volumeClaimTemplate = {
            spec = {
              resources = {
                requests = {
                  storage = "${var.alertmanager_pvc_size}Gi"
                }
              }
              accessModes = ["ReadWriteOnce"]
            }
          }
        } : {}
      }
    }
  }
  # with credential gets always interpreted as string
  alertmanager_config_receivers = <<EOL
---
alertmanager:
  config:
    receivers:
      ${join("\n      ", split("\n", var.alertmanager_config_receivers))}
EOL

  # alertmanager_receivers (form, list) replaces the credential text above;
  # without it the rendering is exactly the previous one.
  alertmanager_receivers_values = length(var.alertmanager_receivers) == 0 ? local.alertmanager_config_receivers : yamlencode({
    alertmanager = {
      config = {
        receivers = var.alertmanager_receivers
      }
    }
  })

  # https://github.com/grafana-community/helm-charts/blob/main/charts/grafana/values.yaml
  grafana_helm_vars = {
    grafana = {
      # Grafana storage is a RWO PVC: a RollingUpdate deadlocks when the new pod
      # lands on another node (Multi-Attach error). Stop the old pod first.
      deploymentStrategy = {
        type = "Recreate"
      }
      # k8s-sidecar >= 2.x (Python 3.13+) enforces strict X.509 and rejects
      # API server certificates without Authority Key Identifier (Scaleway
      # Kapsule): "certificate verify failed: Missing Authority Key Identifier".
      sidecar = {
        skipTlsVerify = true
      }
      dashboards = {
        default = var.grafana_dashboard_import
      }
      "grafana.ini" = {
        feature_toggles = {
          enable = var.grafana_feature_toggles
        }
        server = {
          root_url = "https://${var.grafana_domain_name}"
        }
        auth = {
          oauth_allow_insecure_email_lookup = var.grafana_oauth_allow_insecure_email_lookup
        }
      }
      alerting = {
        # rules template can contains {{}}. This need to be escaped to avoid helm rendering it
        "rules.yaml" = yamldecode(replace(replace(replace(yamlencode(var.grafana_alert_rules), "{{", "@@Start@@"), "}}", "{{`}}`}}"), "@@Start@@", "{{`{{`}}"))
      }
    }
  }

  # with credential gets always interpreted as string
  grafana_additional_datasources = yamlencode({
    grafana = {
      additionalDataSources = var.grafana_additional_datasources
    }
  })


  global_values = yamlencode(provider::deepmerge::mergo(
    {
      crds = {
        upgradeJob = {
          enabled = true
        }
      }

      # ALERTMANAGER
      alertmanager = {
        enabled = var.alertmanager_install
        # Exposure: Ingress with nginx basic auth by default, or a Gateway API
        # HTTPRoute behind an Envoy Gateway basic auth SecurityPolicy
        # (alertmanager-gateway.tf) when alertmanager_gateway_name is set. The
        # Ingress is then removed, unless alertmanager_gateway_keep_ingress is
        # true (migration: test the route before external-dns moves the record).
        ingress = {
          enabled = var.alertmanager_install && (var.alertmanager_gateway_name == "" || var.alertmanager_gateway_keep_ingress)
          hosts = [
            var.alertmanager_domain_name
          ]
          annotations = {
            "nginx.ingress.kubernetes.io/auth-type"        = "basic"
            "nginx.ingress.kubernetes.io/auth-secret"      = kubernetes_secret.alertmanager_basic_auth[0].metadata[0].name
            "nginx.ingress.kubernetes.io/auth-secret-type" = "auth-map"
          }
        }

        route = {
          main = {
            enabled   = var.alertmanager_install && var.alertmanager_gateway_name != ""
            hostnames = [var.alertmanager_domain_name]
            parentRefs = [merge(
              { name = var.alertmanager_gateway_name },
              var.alertmanager_gateway_namespace != "" ? { namespace = var.alertmanager_gateway_namespace } : {},
              var.alertmanager_gateway_section_name != "" ? { sectionName = var.alertmanager_gateway_section_name } : {},
            )]
          }
        }

        # Prometheus data retention
        alertmanagerSpec = {
          retention = var.enable_alertmanager_persistence ? var.alertmanager_data_retention : "120h"
        }


      }

      # GRAFANA
      grafana = {
        enabled                   = var.grafana_install
        defaultDashboardsEnabled  = var.enable_default_grafana_dashboards
        defaultDashboardsTimezone = var.grafana_default_timezone
        adminPassword             = var.grafana_install ? random_password.grafana_basic_auth_password[0].result : ""
        adminUser                 = local.username

        nodeSelector = var.stack_monitoring_node_selector

        # Exposure: Ingress by default, or a Gateway API HTTPRoute when
        # grafana_gateway_name is set (the Ingress is then removed).
        ingress = {
          enabled = var.grafana_install && var.grafana_gateway_name == ""
          hosts = [
            var.grafana_domain_name
          ]
        }

        route = {
          main = {
            enabled   = var.grafana_install && var.grafana_gateway_name != ""
            hostnames = [var.grafana_domain_name]
            parentRefs = [merge(
              { name = var.grafana_gateway_name },
              var.grafana_gateway_namespace != "" ? { namespace = var.grafana_gateway_namespace } : {},
              var.grafana_gateway_section_name != "" ? { sectionName = var.grafana_gateway_section_name } : {},
            )]
          }
        }

        sidecar = {
          datasources = {
            alertmanager = {
              handleGrafanaManagedAlerts = true
            }
          }
        }

        # Grafana data persistency
        persistence = {
          enabled = var.enable_grafana_persistence
          type    = "pvc"
          accessModes = [
            "ReadWriteOnce"
          ]
          size = "${var.grafana_pvc_size}Gi"
        }

        operator = {
          folder = "Kubernetes"
        }
      }

      # PROMETHEUS
      prometheus = {
        enabled = var.prometheus_install

        # Exposure: Ingress with basic auth by default, or a Gateway API HTTPRoute
        # behind the authentik OIDC SecurityPolicy (prometheus-gateway.tf) when
        # prometheus_gateway_name is set (the Ingress is then removed).
        ingress = {
          enabled = var.prometheus_install && var.prometheus_gateway_name == ""
          hosts = [
            var.prometheus_domain_name
          ]
          annotations = {
            "nginx.ingress.kubernetes.io/auth-type"        = "basic"
            "nginx.ingress.kubernetes.io/auth-secret"      = kubernetes_secret.prometheus_basic_auth[0].metadata[0].name
            "nginx.ingress.kubernetes.io/auth-secret-type" = "auth-map"
          }
        }

        route = {
          main = {
            enabled   = var.prometheus_install && var.prometheus_gateway_name != ""
            hostnames = [var.prometheus_domain_name]
            parentRefs = [merge(
              { name = var.prometheus_gateway_name },
              var.prometheus_gateway_namespace != "" ? { namespace = var.prometheus_gateway_namespace } : {},
              var.prometheus_gateway_section_name != "" ? { sectionName = var.prometheus_gateway_section_name } : {},
            )]
          }
        }

        prometheusSpec = {
          # The chart derives it from the Ingress host; kept when the Ingress is off.
          externalUrl                             = "http://${var.prometheus_domain_name}/"
          serviceMonitorSelectorNilUsesHelmValues = false
          # Prometheus data retention
          retention = var.enable_prometheus_persistence ? var.prometheus_data_retention : "10d"
        }


      }

      defaultRules = {
        appNamespacesTarget = var.prometheus_rules_namespaces
      }


      # kube-state-metrics
      # In order to get annotations on kube_namespace_annotations metrics, we need to allow it on kube-state-metrics
      # https://github.com/kubernetes/kube-state-metrics/issues/1582

      kube-state-metrics = {
        nodeSelector = var.stack_monitoring_node_selector
        metricAnnotationsAllowList = [
          "namespaces=[*]"
        ]
      }
    },

    {
      for k, v in toset(var.disable_component_scraping) :
      k => {
        enabled = false
      }
    },
    # Disable monitoring rule
    # https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack/templates/prometheus/rules-1.14
    {
      defaultRules = {
        rules = {
          for k, v in toset(local.default_rules_disabled) :
          k => false
        }
      }
    },
    # Disable specific Alert from rules
    # Usefull if alert not used or overrided
    try(length(local.default_alerts_disabled) > 0, false) ?
    {
      defaultRules = {
        disabled = {
          for k, v in toset(local.default_alerts_disabled) :
          k => false
        }
      }
    } : null,

  ))
}

resource "helm_release" "kube_prometheus_stack" {
  lifecycle {
    precondition {
      condition     = length(var.alertmanager_receivers) == 0 || trimspace(coalesce(var.alertmanager_config_receivers, " ")) == ""
      error_message = "alertmanager_receivers replaces alertmanager_config_receivers: empty the receivers credential field when the form field is used."
    }
  }

  # The Prometheus OIDC gate exists before the chart creates the route it protects,
  # so prometheus.<domain> is never served on the Gateway without sign-in.
  # The SecurityPolicies exist before the routes: a route is never exposed without its auth.
  depends_on = [kubernetes_manifest.prometheus_sso, kubernetes_manifest.alertmanager_basic_auth, kubernetes_manifest.alertmanager_sso]

  name       = "kube-prometheus-stack"
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-prometheus-stack"
  version    = "94.3.0"
  namespace  = var.namespace

  values = [
    # file("${path.module}/values.yaml"),
    # general vars
    yamlencode(local.global_helm_vars),

    # alertmanager
    yamlencode(local.alertmanager_helm_vars),
    local.alertmanager_receivers_values,

    # grafana
    yamlencode(local.grafana_helm_vars),
    local.dashboard_default_provider,

    # prometheus
    yamlencode(local.prometheus_helm_vars),
    local.grafana_additional_datasources,

    local.global_values
  ]
}
