# Live integration test. It CREATES REAL RESOURCES in your AWS account and
# destroys them when it finishes. Expect 15-30 minutes, mostly CloudFront
# deploying and deleting, and a cost of well under $0.01.
#
#   terraform init -test-directory=tests/integration
#   terraform test -test-directory=tests/integration
#
# Requires AWS credentials and curl 7.84 or later. No domain is needed: the
# site is tested at its dxxxx.cloudfront.net address.

provider "aws" {
  region = "us-east-1"
}

run "deploy" {
  variables {
    name           = "staticsite-test"
    error_document = "404.html"
    # The test uploads objects, so destroy must be able to empty the bucket.
    force_destroy = true
  }
}

run "upload" {
  module {
    source = "./tests/integration/content"
  }

  variables {
    bucket = run.deploy.s3_bucket_name
  }
}

run "root_serves_index" {
  module {
    source = "./tests/integration/probe"
  }

  variables {
    url = run.deploy.website_url
  }

  assert {
    condition     = data.external.probe.result.code == "200" && strcontains(data.external.probe.result.body, "page:home")
    error_message = "Expected the home page, got ${data.external.probe.result.code}: ${data.external.probe.result.body}"
  }
  assert {
    condition     = data.external.probe.result.hsts != ""
    error_message = "The managed security headers policy should add Strict-Transport-Security."
  }
}

run "directory_path_serves_its_index" {
  module {
    source = "./tests/integration/probe"
  }

  variables {
    url = "${run.deploy.website_url}about/"
  }

  assert {
    condition     = data.external.probe.result.code == "200" && strcontains(data.external.probe.result.body, "page:about")
    error_message = "Expected the about page, got ${data.external.probe.result.code}: ${data.external.probe.result.body}"
  }
}

run "extensionless_path_redirects_to_directory" {
  module {
    source = "./tests/integration/probe"
  }

  variables {
    url = "${run.deploy.website_url}about?x=1"
  }

  assert {
    condition     = data.external.probe.result.code == "301" && data.external.probe.result.location == "/about/?x=1"
    error_message = "Expected 301 to /about/?x=1, got ${data.external.probe.result.code} ${data.external.probe.result.location}"
  }
}

run "missing_object_serves_error_document" {
  module {
    source = "./tests/integration/probe"
  }

  variables {
    url = "${run.deploy.website_url}missing.html"
  }

  assert {
    condition     = data.external.probe.result.code == "404" && strcontains(data.external.probe.result.body, "page:404")
    error_message = "Expected the 404 page with status 404, got ${data.external.probe.result.code}: ${data.external.probe.result.body}"
  }
}

run "http_redirects_to_https" {
  module {
    source = "./tests/integration/probe"
  }

  variables {
    url = replace(run.deploy.website_url, "https://", "http://")
  }

  assert {
    condition     = data.external.probe.result.code == "301" && startswith(data.external.probe.result.location, "https://")
    error_message = "Expected a redirect to HTTPS, got ${data.external.probe.result.code} ${data.external.probe.result.location}"
  }
}

run "bucket_is_not_publicly_readable" {
  module {
    source = "./tests/integration/probe"
  }

  variables {
    url = "https://${run.deploy.s3_bucket_name}.s3.amazonaws.com/index.html"
  }

  assert {
    condition     = data.external.probe.result.code == "403"
    error_message = "Direct S3 access should be denied, got ${data.external.probe.result.code}."
  }
}
