# Only TLS >= 1.2
resource "cloudflare_zone_setting" "min_tls_version" {
  zone_id    = data.cloudflare_zone.main.zone_id
  setting_id = "min_tls_version"
  value      = "1.2"
}

# TLS 1.3 on
resource "cloudflare_zone_setting" "tls_1_3" {
  zone_id    = data.cloudflare_zone.main.zone_id
  setting_id = "tls_1_3"
  value      = "on"
}

# Redirect http:// -> https:// .
resource "cloudflare_zone_setting" "always_use_https" {
  zone_id    = data.cloudflare_zone.main.zone_id
  setting_id = "always_use_https"
  value      = "on"
}
