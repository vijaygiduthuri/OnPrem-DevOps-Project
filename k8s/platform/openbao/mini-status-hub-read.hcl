# OpenBao policy: read-only access to the app's secrets.
# Used by the stats service (Phase 10) and External Secrets.
path "secret/data/mini-status-hub/*" {
  capabilities = ["read"]
}

path "secret/metadata/mini-status-hub/*" {
  capabilities = ["read", "list"]
}
