# Custom domain at another DNS provider. See "Using another DNS provider" in
# the README for the phased apply.
module "site" {
  source = "../.."

  name         = "my-site"
  domain_names = var.domain_names
}
