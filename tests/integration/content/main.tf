# Test helper: uploads a tiny site. Each page contains a marker the probes
# look for.

terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }
  }
}

variable "bucket" {
  type = string
}

locals {
  pages = {
    "index.html"       = "page:home"
    "about/index.html" = "page:about"
    "404.html"         = "page:404"
  }
}

resource "aws_s3_object" "page" {
  for_each = local.pages

  bucket       = var.bucket
  key          = each.key
  content      = "<!doctype html><title>${each.value}</title><p>${each.value}</p>\n"
  content_type = "text/html; charset=utf-8"
}
