resource "google_compute_ssl_policy" "keycloak" {
  name            = "keycloak-ssl-policy"
  profile         = "RESTRICTED"
  min_tls_version = "TLS_1_2"
}
