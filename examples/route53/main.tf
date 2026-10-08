# Custom domain in Route 53: the module creates the certificate, validates it,
# and creates the alias records in one apply.
module "site" {
  source = "../.."

  name              = "my-site"
  domain_names      = [var.zone_name, "www.${var.zone_name}"]
  route53_zone_name = var.zone_name
  error_document    = "404.html"

  # Optional: serve only these countries. Enforced by CloudFront at no cost.
  geo_restriction = {
    type      = "whitelist"
    locations = ["US", "CA"]
  }
}
