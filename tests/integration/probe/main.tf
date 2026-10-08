# Test helper: makes one HTTP request without following redirects and reports
# the status code, Location and Strict-Transport-Security headers, and the
# start of the body.

terraform {
  required_providers {
    external = {
      source  = "hashicorp/external"
      version = ">= 2.3, < 3.0"
    }
  }
}

variable "url" {
  type = string
}

data "external" "probe" {
  program = ["sh", "${path.module}/probe.sh", var.url]
}
