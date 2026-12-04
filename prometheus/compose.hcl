variable "base_domain" {
  default = "missing.environment.variable"
}

job "prometheus" {
  datacenters = ["home"]
  type = "service"

  group "prometheus" {

    network {
      mode = "bridge"

      port "envoy_metrics_prometheus" { to = 9101 }
//      port "envoy_metrics_pushgateway" { to = 9102 }
    }

    service {
      name = "prometheus"
      
      port = 9090

      check {
        type     = "http"
        path     = "/-/ready"
        interval = "5s"
        timeout  = "2s"
        expose   = true # required for Connect
      }

      tags = [
        "traefik.enable=true",
        "traefik.consulcatalog.connect=true",
        "traefik.http.routers.prometheus.rule=Host(`prometheus.lab.${var.base_domain}`)"
      ]

      meta {
        envoy_metrics_port = "${NOMAD_HOST_PORT_envoy_metrics_prometheus}" # make envoy metrics port available in Consul
      }
      connect {
        sidecar_service {
          proxy {
            config {
              envoy_prometheus_bind_addr = "0.0.0.0:9101"
            }
          }
        }

        sidecar_task {
          resources {
            cpu    = 50
            memory = 48
          }
        }
      }
    }
/*
    service { // experimental service for pushes from CrowdSec, WIP
      name = "prometheus-pushgateway"
      
      port = 9091

      check {
        type     = "http"
        path     = "/-/ready"
        interval = "5s"
        timeout  = "2s"
        expose   = true # required for Connect
      }

      tags = [
        "traefik.enable=true",
        "traefik.consulcatalog.connect=true",
        "traefik.http.routers.prom-push.rule=Host(`prom-push.lab.${var.base_domain}`)"
      ]

      meta {
        envoy_metrics_port = "${NOMAD_HOST_PORT_envoy_metrics_pushgateway}" # make envoy metrics port available in Consul
      }
      connect {
        sidecar_service {
          proxy {
            config {
              envoy_prometheus_bind_addr = "0.0.0.0:9102"
            }
          }
        }

        sidecar_task {
          resources {
            cpu    = 50
            memory = 48
          }
        }
      }
    }
*/
    task "server" {
      driver = "docker"

      config {
        image = "prom/prometheus:latest"

        args = [
                "--config.file", "/local/prometheus/prometheus.yaml",
                "--web.enable-otlp-receiver",
                "--web.enable-remote-write-receiver",               // required for metric pushes from Alloy
                "--enable-feature=promql-experimental-functions",   // required for otlp support
                "--log.level", "info"
               ]
      }

      env {
        TZ = "Europe/Berlin"
      }

      template {
        data        = file("config/prometheus.yaml")
        destination = "local/prometheus/prometheus.yaml"
      }

      resources {
        cpu    = 5000
        memory = 1024
      }

      volume_mount {
        volume      = "prometheus"
        destination = "/prometheus"
      }    
    }
/*
    # Push gateway, see https://github.com/sa06/prometheus-pushgateway/blob/master/README.md
    #  currently used by crowdsec to push geocoded intrusion attempts
    task "push-gateway" {
      lifecycle {
        hook = "prestart"
        sidecar = true
      }
      
      driver = "docker"
      config {
        image = "prom/pushgateway:latest"
      }

      env {
        TZ = "Europe/Berlin"
      }

      resources {
        cpu    = 200
        memory = 48
      }
    }    
*/

     // fixes permission on the mounted iSCSI storage volume
    task "fix-permissions" {
      driver = "docker"
      lifecycle {
        hook    = "prestart"
        sidecar = false
      }

      config {
        image   = "busybox:latest"
        command = "chown"
        args    = ["-R", "nobody:nobody", "/prometheus"]
      }

      volume_mount {
        volume      = "prometheus"
        destination = "/prometheus"
      }

      resources {
        cpu    = 50
        memory = 32
      }
    }

    // snmp exporter for the Synology metrics
    task "synology-exporter" {

      driver = "docker"
      config {
        image = "prom/snmp-exporter:latest"

        args  = [
          "--config.file=/local/snmp-synology.yaml"
        ]
      }

      env {
        TZ = "Europe/Berlin"
      }

      template {
        data        = file("config/snmp-synology.yaml")
        destination = "local/snmp-synology.yaml"
      }

      resources {
        cpu    = 100
        memory = 36
      }
    }

    volume "prometheus" {
      type            = "csi"
      source          = "prometheus"
      access_mode     = "single-node-writer"
      attachment_mode = "file-system"
    }
  }

  group "exporters" {

    network {
      mode = "bridge"

      port "unpoller_metrics" { to = 9130 }
      port "synology_metrics" { to = 9116 }
    }

    # Unpoller port to get network metrics into Prometheus
    service {
      name = "unifi-network-exporter"

      port = 9130

      meta { # make envoy metrics port available in Consul
        metrics_port = "${NOMAD_HOST_PORT_unpoller_metrics}"
      }
    }

    # Unifi exporter for Prometheus
    task "unifi-exporter" {

      driver = "docker"
      config {
        image = "ghcr.io/unpoller/unpoller:latest"

        args  = [
          "--config=/secrets/unpoller.yaml"
        ]
      }

      env {
        TZ = "Europe/Berlin"
      }

      template {
        destination = "/secrets/unpoller.yaml"
        data = <<EOH
poller:
  debug: false
  quiet: true

prometheus:
  disable:       false
  http_listen:   "0.0.0.0:9130"

unifi:
  defaults:
    url:  "https://unifi.home"
    verify_ssl: false
{{- with nomadVar "nomad/jobs/prometheus" }}
    user: {{ .unifi_user }}
    pass: {{ .unifi_pass }}
{{- end }}
    sites:
      - all
    timeout: 60s
    save_dpi:    true
    save_sites:  true
    hash_pii:    false
EOH
      }
      resources {
        cpu    = 50
        memory = 64
      }
    }
  }
}
