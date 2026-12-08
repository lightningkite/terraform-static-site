variable "domain_name_zone" {
  type = string
}
variable "domain_name" {
  type = string
}
variable "enable_ipv6" {
  type    = bool
  default = true
}
variable "content_security_policy" {
  type = map(list(string))
  default = {
    default-src : [
      "*",
      "'unsafe-eval'",
      "'wasm-unsafe-eval'",
      "'unsafe-inline'",
      "data:",
      "mediastream:",
      "blob:",
      "filesystem:",
      "about:",
      "ws:",
      "wss:",
    ]
    frame-src : [
      "*",
      "data:",
      "blob:",
    ]
    form-action : [
      "*"
    ]
    frame-ancestors : [
      "*",
      "data:",
      "blob:",
    ]
  }
}
variable "geo_restrictions_mode" {
  type    = string
  default = "none"
  validation {
    condition = contains([
      "none",
      "whitelist",
      "blacklist",
    ], var.geo_restrictions_mode)
    error_message = "Must be one of none, whitelist, blacklist"
  }
}
variable "geo_restrictions_list" {
  type    = list(string)
  default = []
}
variable "react_mode" {
  type    = bool
  default = false
}
variable "referrer_policy" {
  type    = string
  default = "same-origin"
}
variable "viewer_request_function_arn" {
  description = "ARN of a CloudFront Function to run on viewer-request for the site's default cache behavior. Omit for none."
  type        = string
  default     = null
}
variable "viewer_response_function_arn" {
  description = "ARN of a CloudFront Function to run on viewer-response for the site's default cache behavior. Omit for none."
  type        = string
  default     = null
}
variable "origin_response_lambda_arn" {
  description = "Qualified (versioned) ARN of a Lambda@Edge function to run on origin-response for the site's default cache behavior. Omit for none."
  type        = string
  default     = null
}
variable "custom_headers" {
  description = "Custom response headers added to the CloudFront response headers policy, keyed by header name."
  type = map(object({
    value    = string
    override = optional(bool, true)
  }))
  default = {}
}

data "aws_route53_zone" "main" {
  name = var.domain_name_zone
}

resource "aws_acm_certificate" "web" {
  provider          = aws.acm
  domain_name       = var.domain_name
  validation_method = "DNS"
  lifecycle { create_before_destroy = true }
}
resource "aws_route53_record" "web" {
  zone_id = data.aws_route53_zone.main.zone_id
  name    = tolist(aws_acm_certificate.web.domain_validation_options)[0].resource_record_name
  type    = tolist(aws_acm_certificate.web.domain_validation_options)[0].resource_record_type
  records = [tolist(aws_acm_certificate.web.domain_validation_options)[0].resource_record_value]
  ttl     = "300"
}
resource "aws_acm_certificate_validation" "web" {
  provider                = aws.acm
  certificate_arn         = aws_acm_certificate.web.arn
  validation_record_fqdns = [aws_route53_record.web.fqdn]
}
resource "aws_route53_record" "web_cloudfront" {
  name    = var.domain_name
  zone_id = data.aws_route53_zone.main.zone_id
  type    = "A"

  alias {
    name                   = aws_cloudfront_distribution.main.domain_name
    zone_id                = aws_cloudfront_distribution.main.hosted_zone_id
    evaluate_target_health = true
  }
}
resource "aws_route53_record" "web_cloudfront_ipv6" {
  name    = var.domain_name
  zone_id = data.aws_route53_zone.main.zone_id
  type    = "AAAA"

  alias {
    name                   = aws_cloudfront_distribution.main.domain_name
    zone_id                = aws_cloudfront_distribution.main.hosted_zone_id
    evaluate_target_health = true
  }
}

data "aws_cloudfront_cache_policy" "static" {
  name = "Managed-CachingOptimized"
}

resource "aws_cloudfront_distribution" "main" {
  depends_on          = [aws_s3_bucket.files]
  enabled             = true
  is_ipv6_enabled     = var.enable_ipv6
  aliases             = [var.domain_name]
  default_root_object = "index.html"

  origin {
    domain_name = aws_s3_bucket_website_configuration.files.website_endpoint
    origin_id   = "origin-${var.domain_name}"
    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "http-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }
  default_cache_behavior {
    allowed_methods            = ["GET", "HEAD", "OPTIONS"]
    cached_methods             = ["GET", "HEAD", "OPTIONS"]
    target_origin_id           = "origin-${var.domain_name}"
    viewer_protocol_policy     = "redirect-to-https" # other options - https only, http
    response_headers_policy_id = aws_cloudfront_response_headers_policy.webapp_security_headers.id
    cache_policy_id            = data.aws_cloudfront_cache_policy.static.id

    dynamic "function_association" {
      for_each = var.viewer_request_function_arn != null ? [1] : []
      content {
        event_type   = "viewer-request"
        function_arn = var.viewer_request_function_arn
      }
    }

    dynamic "function_association" {
      for_each = var.viewer_response_function_arn != null ? [1] : []
      content {
        event_type   = "viewer-response"
        function_arn = var.viewer_response_function_arn
      }
    }

    dynamic "lambda_function_association" {
      for_each = var.origin_response_lambda_arn != null ? [1] : []
      content {
        event_type   = "origin-response"
        lambda_arn   = var.origin_response_lambda_arn
        include_body = false
      }
    }
  }

  dynamic "custom_error_response" {
    for_each = var.react_mode ? [403, 404] : []
    content {
      error_caching_min_ttl = 300
      error_code            = custom_error_response.value
      response_code         = 200
      response_page_path    = "/index.html"
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = var.geo_restrictions_mode
      locations        = var.geo_restrictions_list
    }
  }

  viewer_certificate {
    # Reference the validation resource (not the certificate directly) so the
    # distribution is not created until DNS validation has completed.
    acm_certificate_arn      = aws_acm_certificate_validation.web.certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }
}

resource "aws_cloudfront_response_headers_policy" "webapp_security_headers" {
  name = "webapp-security-headers-${replace(var.domain_name, "/[^a-zA-Z0-9\\-]/", "-")}"
  security_headers_config {
    content_type_options {
      override = true
    }
    frame_options {
      frame_option = "DENY"
      override     = true
    }
    referrer_policy {
      referrer_policy = var.referrer_policy
      override        = true
    }
    xss_protection {
      mode_block = true
      protection = true
      override   = true
    }
    strict_transport_security {
      access_control_max_age_sec = "63072000"
      include_subdomains         = true
      preload                    = true
      override                   = true
    }
    content_security_policy {
      content_security_policy = join("; ", [
        for key, value in var.content_security_policy : "${key} ${join(" ", value)}"
      ])
      override = true
    }
  }
  dynamic "custom_headers_config" {
    for_each = length(var.custom_headers) > 0 ? [1] : []
    content {
      dynamic "items" {
        for_each = var.custom_headers
        content {
          header   = items.key
          value    = items.value.value
          override = items.value.override
        }
      }
    }
  }
}

# Invalidate CloudFront cache after S3 files are updated
# This ensures users get fresh content immediately after deployment
resource "terraform_data" "cloudfront_invalidation" {
  # Trigger invalidation when source files change (computed before upload, so stable during plan)
  triggers_replace = {
    files_hash = md5(join(",", [for k, v in module.template_files.files : v.digests.md5]))
  }

  # Ensure S3 uploads complete before invalidation
  depends_on = [aws_s3_object.app_storage]

  provisioner "local-exec" {
    command = "aws cloudfront create-invalidation --distribution-id ${aws_cloudfront_distribution.main.id} --paths '/*'"
  }
}
