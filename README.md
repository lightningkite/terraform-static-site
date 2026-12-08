# terraform-static-site

A Terraform module for deploying a static website on AWS using **S3**, **CloudFront**, **Route 53**, and **ACM**, with optional **CloudFront Functions** and **Lambda@Edge** that you define yourself.

## Features

- **S3-hosted static site** with CloudFront CDN in front
- **HTTPS** via ACM certificate with automatic DNS validation
- **www redirect** — optional `www.example.com` → `example.com`
- **Smart cache control** — content-hashed assets (Vite/Webpack) get immutable caching; unhashed files always revalidate
- **Automatic CloudFront invalidation** on deploy
- **Security headers** — CSP, HSTS, X-Content-Type-Options, X-Frame-Options, XSS-Protection, Referrer-Policy
- **React/SPA mode** — optional 403/404 → `index.html` rewrite for client-side routing
- **Geo-restrictions** — optional whitelist/blacklist by country
- **Edge functions** — attach your own CloudFront Functions or Lambda@Edge functions to any event
- **robots.txt** — auto-generated disallow-all by default

## Usage

```hcl
module "static_site" {
  source = "github.com/lightningkite/terraform-static-site"

  providers = {
    aws     = aws
    aws.acm = aws.us_east_1  # ACM certs for CloudFront must be in us-east-1
  }

  deployment_name      = "my-app"
  domain_name_zone     = "example.com"
  domain_name          = "app.example.com"
  dist_folder          = "${path.module}/dist"
  react_mode           = true
}
```

### With Edge Functions

```hcl
module "static_site" {
  source = "github.com/lightningkite/terraform-static-site"

  providers = {
    aws     = aws
    aws.acm = aws.us_east_1
  }

  deployment_name      = "my-app"
  domain_name_zone     = "example.com"
  domain_name          = "app.example.com"
  dist_folder          = "${path.module}/dist"
  react_mode           = true

  lambda_function_associations = {
    "origin-response" = aws_lambda_function.edge.qualified_arn
  }
}
```

## Required Providers

This module requires **two** AWS provider configurations:

| Provider   | Purpose                                          |
|------------|--------------------------------------------------|
| `aws`      | Primary provider for S3, Route 53, etc.          |
| `aws.acm`  | Must be in `us-east-1` for CloudFront ACM certs |

```hcl
provider "aws" {
  region = "us-west-2"
}

provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
}
```

## Variables

### Required

| Variable            | Type     | Description                                |
|---------------------|----------|--------------------------------------------|
| `deployment_name`   | `string` | Name prefix for resources (S3 buckets, etc.) |
| `domain_name_zone`  | `string` | Route 53 hosted zone name (e.g., `example.com`) |
| `domain_name`       | `string` | Full domain for the site (e.g., `app.example.com`) |
| `dist_folder`       | `string` | Path to the local build output directory to upload |

### Optional

| Variable                  | Type                  | Default        | Description |
|---------------------------|-----------------------|----------------|-------------|
| `react_mode`              | `bool`                | `false`        | Enable SPA fallback (rewrites 403/404 to `/index.html`) |
| `content_security_policy` | `map(list(string))`   | *(permissive)* | CSP directives as a map of directive → values. **The default is intentionally permissive and provides essentially no protection — see [Content Security Policy](#content-security-policy) below.** |
| `referrer_policy`         | `string`              | `"same-origin"`| Referrer-Policy header value |
| `geo_restrictions_mode`   | `string`              | `"none"`       | `"none"`, `"whitelist"`, or `"blacklist"` |
| `geo_restrictions_list`   | `list(string)`        | `[]`           | Country codes for geo-restriction |
| `create_robots_txt`       | `bool`                | `true`         | Auto-generate a disallow-all `robots.txt` |
| `enable_www_redirect`     | `bool`                | `true`         | Create the `www.` → apex redirect (bucket, certificate, distribution and DNS) |
| `enable_ipv6`             | `bool`                | `true`         | Enable IPv6 on the site's distribution |
| `custom_headers`          | `map(object)`         | `{}`           | Extra response headers, keyed by header name: `{ value = string, override = optional(bool, true) }` |
| `function_associations`   | `map(string)`         | `{}`           | CloudFront Function ARNs for the site (not the www redirect), keyed by event type: `viewer-request`, `viewer-response`. |
| `lambda_function_associations` | `map(string)`    | `{}`           | Qualified Lambda@Edge ARNs for the site (not the www redirect), keyed by event type: `viewer-request`, `viewer-response`, `origin-request`, `origin-response`. |
| `error_document`          | `string`              | `"index.html"` | Page S3 serves, with its error status, for a missing path. With `react_mode` on, CloudFront serves `/index.html` instead. |

## Architecture

```
                   ┌──────────────┐
                   │   Route 53   │
                   │  DNS Records │
                   └──────┬───────┘
                          │
              ┌───────────┴───────────┐
              │                       │
     ┌────────▼────────┐    ┌────────▼────────┐
     │   CloudFront    │    │   CloudFront    │
     │  (main site)    │    │ (www redirect)  │
     │  + Security     │    └────────┬────────┘
     │    Headers      │             │
     │  + Functions    │    ┌────────▼────────┐
     │    (optional)   │    │   S3 Bucket     │
     └────────┬────────┘    │ (www redirect)  │
              │             └─────────────────┘
     ┌────────▼────────┐
     │   S3 Bucket     │
     │  (site files)   │
     └─────────────────┘
```

## Outputs

| Output                     | Description |
|----------------------------|-------------|
| `distribution_id`          | ID of the site's CloudFront distribution |
| `distribution_arn`         | ARN of the site's CloudFront distribution |
| `distribution_domain_name` | `*.cloudfront.net` domain of the site's distribution |
| `bucket_name`              | Name of the S3 bucket holding the site files |
| `bucket_arn`               | ARN of the S3 bucket holding the site files |

## Cache Behavior

The module automatically sets `Cache-Control` headers on uploaded S3 objects:

| Pattern | Cache-Control | Example |
|---------|--------------|---------|
| Vite-style hash (`name-HASH.ext`) | `max-age=31536000, immutable` | `index-D4kpuNiu.js` |
| Webpack-style hash (`name.HASH.ext`) | `max-age=31536000, immutable` | `main.a1b2c3d4.js` |
| No hash detected | `no-cache` | `index.html` |

## Content Security Policy

The `content_security_policy` variable is emitted as the `Content-Security-Policy`
response header (via the CloudFront response-headers policy) and takes a map of
directive → list of allowed sources:

```hcl
content_security_policy = {
  default-src = ["'self'"]
  script-src  = ["'self'", "https://cdn.example.com"]
  style-src   = ["'self'", "'unsafe-inline'"]
  img-src     = ["'self'", "data:"]
  connect-src = ["'self'", "https://api.example.com"]
}
```

> ⚠️ **The default value is intentionally permissive and provides essentially
> no security benefit.** It sets `default-src *` with `'unsafe-inline'`,
> `'unsafe-eval'`, and wildcard `frame-ancestors`, which allows scripts, styles,
> and connections from any origin. This maximizes compatibility out of the box
> but effectively disables CSP as a protection. **For any production site you
> should override this variable with a policy scoped to the specific origins
> your app actually uses.**

Note that the module also sets `X-Frame-Options: DENY` unconditionally. Because
`X-Frame-Options` takes precedence over CSP `frame-ancestors` in browsers that
support both, the site cannot be framed regardless of the `frame-ancestors`
value in your CSP.

## Edge Functions

The module does not create CloudFront Functions or Lambda@Edge functions. Define them yourself and pass their ARNs, keyed by event type:

```hcl
function_associations = {
  "viewer-request" = aws_cloudfront_function.rewrite.arn
}
lambda_function_associations = {
  "origin-response" = aws_lambda_function.edge.qualified_arn
}
```

Each event can have only one function, and CloudFront Functions only run on viewer events. Lambda@Edge functions must be in `us-east-1` and published (`publish = true`), and need their qualified (versioned) ARN.

If the function needs to read the site's files, grant its role access using the module's `bucket_arn` output. The module used to grant `s3:GetObject` and `s3:ListBucket` on that bucket.
