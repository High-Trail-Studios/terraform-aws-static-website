# The smallest useful deployment: a private bucket behind CloudFront, served
# at the dxxxx.cloudfront.net domain. No domain, certificate or DNS needed.
module "site" {
  source = "../.."

  name           = "my-site"
  error_document = "404.html"
}
