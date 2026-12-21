# Infraestrutura (Terraform)

Toda a infraestrutura GCP fica em `infrastructure/terraform`.

## Estrutura

```
infrastructure/terraform/
├── main.tf          # chama os módulos network e gke
├── secrets.tf       # API do Secret Manager + permissão do ESO
├── keycloak.tf      # senha do admin inicial do Keycloak no Secret Manager
├── monitoring.tf    # senha do admin do Grafana no Secret Manager
├── cloudflare.tf    # Cloudflare Tunnel, rotas, DNS e token no Secret Manager
├── cloudflare-zone.tf # TLS mínimo, TLS 1.3 e Always Use HTTPS da zona
├── cloudflare-waf.tf  # regra de WAF customizada e rate limit de login
├── cloudflare-access.tf # Cloudflare Access na frente do /admin e do realm master
├── variables.tf     # project_id, region, cluster_name, environment
├── outputs.tf       # nome do cluster, IP e domínio do Keycloak
├── versions.tf      # versão do provider e backend GCS do state
└── modules/
    ├── network/     # VPC, sub-rede, faixas secundárias, Private Service Access
    ├── gke/         # cluster e node pool
    └── database/    # Cloud SQL, banco, usuário, senha e credenciais no Secret Manager
```

## Recursos criados

| Recurso                                                       | Módulo/arquivo       | Descrição                                                                                                                                            |
| ------------------------------------------------------------- | -------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- |
| `google_compute_network.vpc`                                  | network              | VPC `keycloak-vpc`, sem sub-redes automáticas                                                                                                        |
| `google_compute_subnetwork.subnet`                            | network              | Sub-rede `10.10.0.0/20` com faixas para pods e services                                                                                              |
| `google_container_cluster.primary`                            | gke                  | Cluster `keycloak-gke`, zonal, VPC-native, Workload Identity, Dataplane V2, nós privados por padrão                                                  |
| `google_container_node_pool.private_nodes`                    | gke                  | Pool `keycloak-private-pool`: 2 nós `e2-standard-2`, disco 20 GB `pd-balanced`, sem IP público, SA `gke-nodes`, Shielded Nodes                       |
| `google_service_account.gke_nodes`                            | gke                  | SA dos nós do pool do Keycloak                                                                                                                       |
| `google_project_iam_member.gke_nodes_default`                 | gke                  | `roles/container.defaultNodeServiceAccount` (logs e métricas) para a SA dos nós                                                                      |
| `google_compute_router.router`                                | network              | Cloud Router usado pelo NAT                                                                                                                          |
| `google_compute_router_nat.nat`                               | network              | Cloud NAT `keycloak-nat`: saída para a internet dos nós privados, log só de erros                                                                    |
| `google_project_service.servicenetworking`                    | network              | Liga a API de Service Networking (peering)                                                                                                           |
| `google_compute_global_address.private_service_range`         | network              | Faixa `10.40.0.0/16` reservada para o Cloud SQL                                                                                                      |
| `google_service_networking_connection.private_vpc_connection` | network              | Peering entre a VPC e a VPC do Google                                                                                                                |
| `google_project_service.sqladmin`                             | database             | Liga a API do Cloud SQL                                                                                                                              |
| `random_id.db_suffix`                                         | database             | Sufixo do nome da instância                                                                                                                          |
| `random_password.keycloak_db`                                 | database             | Senha do usuário do banco                                                                                                                            |
| `google_sql_database_instance.keycloak`                       | database             | Postgres 17, `db-f1-micro`, só IP privado, TLS obrigatório, backup diário                                                                            |
| `google_sql_database.keycloak`                                | database             | Banco `keycloak`                                                                                                                                     |
| `google_sql_user.keycloak`                                    | database             | Usuário `keycloak`                                                                                                                                   |
| `google_secret_manager_secret[_version]` (4 segredos)         | database             | `keycloak-db-host` (IP privado), `keycloak-db-name`, `keycloak-db-username`, `keycloak-db-password`                                                  |
| `random_password.keycloak_admin` + segredo                    | keycloak.tf          | `keycloak-admin-password`, senha do admin inicial (24 caracteres)                                                                                    |
| `random_password.grafana_admin` + segredo                     | monitoring.tf        | `grafana-admin-password`, senha do admin do Grafana (24 caracteres)                                                                                  |
| `google_project_service.secretmanager`                        | secrets.tf           | Liga a API do Secret Manager                                                                                                                         |
| `google_project_iam_member.eso_secret_accessor`               | secrets.tf           | Permite que o ESO leia segredos                                                                                                                      |
| `random_bytes.tunnel_secret`                                  | cloudflare.tf        | Segredo do tunnel (32 bytes), gerado e nunca digitado                                                                                                |
| `cloudflare_zero_trust_tunnel_cloudflared.keycloak`           | cloudflare.tf        | Tunnel `keycloak-gke`, com rotas gerenciadas remotamente (`config_src = "cloudflare"`)                                                               |
| `cloudflare_zero_trust_tunnel_cloudflared_config.keycloak`    | cloudflare.tf        | Rotas: `app.leoeju.com.br` → `http://keycloak.keycloak.svc.cluster.local:8080`; resto → 404                                                          |
| `cloudflare_dns_record.keycloak`                              | cloudflare.tf        | CNAME `app` → `<tunnel>.cfargotunnel.com`, com proxy                                                                                                 |
| `google_secret_manager_secret[_version].cloudflared_token`    | cloudflare.tf        | `cloudflared-tunnel-token`, token do conector, entregue pelo ESO                                                                                     |
| `cloudflare_zone_setting` (3)                                 | cloudflare-zone.tf   | TLS mínimo 1.2, TLS 1.3 ligado, Always Use HTTPS (valem para a zona inteira)                                                                         |
| `cloudflare_ruleset.waf_custom`                               | cloudflare-waf.tf    | Regras customizadas da zona (fase `http_request_firewall_custom`): bloqueia `X-Forwarded-For` do cliente. Importado (já existia, criado pelo painel) |
| `cloudflare_ruleset.rate_limit`                               | cloudflare-waf.tf    | Rate limit de login por IP (fase `http_ratelimit`)                                                                                                   |
| `cloudflare_zero_trust_access_identity_provider.otp`          | cloudflare-access.tf | Login do Access por código de uso único (One-time PIN)                                                                                               |
| `cloudflare_zero_trust_access_policy.keycloak_admins`         | cloudflare-access.tf | Permite só os e-mails de `keycloak_admin_emails`; sessão de 8 h                                                                                      |
| `cloudflare_zero_trust_access_application.keycloak_admin`     | cloudflare-access.tf | Protege `/admin` e `/realms/master`                                                                                                                  |

## State remoto

O state fica num bucket GCS (`versions.tf`, backend `gcs`). Isso evita perder o state numa máquina local e permite lock: dois `apply` simultâneos não corrompem nada.

## Outputs

```bash
terraform output
```

| Output                   | Exemplo                     | Uso                                       |
| ------------------------ | --------------------------- | ----------------------------------------- |
| `gke_cluster_name`       | `keycloak-gke`              | `get-credentials`                         |
| `gke_location`           | `us-central1-a`             | `get-credentials`                         |
| `keycloak_public_url`    | `https://app.leoeju.com.br` | URL pública do Keycloak (`KC_HOSTNAME`)   |
| `cloudflare_tunnel_id`   | `xxxxxxxx-...`              | Conferir o tunnel no painel da Cloudflare |
| `keycloak_db_private_ip` | `10.40.0.3`                 | `KC_DB_URL_HOST` do Keycloak              |

## Conectar o kubectl

```bash
gcloud container clusters get-credentials keycloak-gke --zone us-central1-a
kubectl get nodes
```

## Credencial da Cloudflare

O provider `cloudflare` usa um API token com escopo mínimo:

| Tipo    | Permissão                                             | Nível | Usada por                             |
| ------- | ----------------------------------------------------- | ----- | ------------------------------------- |
| Account | Cloudflare Tunnel                                     | Edit  | Tunnel e rotas                        |
| Account | Access: Apps and Policies                             | Edit  | Aplicação e política do Access        |
| Account | Access: Organizations, Identity Providers, and Groups | Edit  | Login por One-time PIN                |
| Zone    | Zone                                                  | Read  | `data "cloudflare_zone"`              |
| Zone    | DNS                                                   | Edit  | Registro `app`                        |
| Zone    | Zone Settings                                         | Edit  | TLS mínimo, TLS 1.3, Always Use HTTPS |
| Zone    | Zone WAF                                              | Edit  | Regras de WAF e rate limit            |
