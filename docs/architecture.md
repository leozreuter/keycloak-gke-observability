# Arquitetura

Visão geral de como os componentes se conectam. Itens marcados como _(planejado)_ ainda não foram implementados.

## Diagrama

```mermaid
flowchart LR
    user["Usuários e aplicações"] -->|"HTTPS (TLS 1.2+)"| cf["Cloudflare<br/>app.leoeju.com.br<br/>TLS, WAF, rate limit,<br/>Access no /admin"]
    sm["GCP Secret Manager"]

    subgraph vpc["VPC keycloak-vpc (Terraform)"]
        subgraph gke["GKE keycloak-gke (zonal, us-central1-a)"]
            cfd["cloudflared<br/>Deployment, 2 réplicas"]
            kc["Keycloak<br/>StatefulSet, 2 réplicas"]
            eso["External Secrets Operator"]
            subgraph mon["namespace monitoring"]
                prom["Prometheus<br/>+ Alertmanager"]
                alloy["Alloy"]
                loki["Loki"]
                graf["Grafana"]
            end
        end
        db["Cloud SQL Postgres 17<br/>só IP privado (peering)"]
    end

    cfd ==>|"tunnel: conexão de SAÍDA (7844)"| cf
    cf -. requisições pelo tunnel .-> cfd
    cfd -->|"HTTP :8080"| kc
    kc --> db
    sm -. Workload Identity .-> eso -. cria Secrets .-> kc
    eso -. token do tunnel .-> cfd
    kc -->|métricas :9000| prom
    cfd -->|métricas :2000| prom
    kc -. stdout .-> alloy -->|logs| loki
    prom --> graf
    loki --> graf
```

Não existe entrada pública no GCP: nenhum Load Balancer, IP público de serviço ou regra de firewall de entrada a partir da internet. A única porta de entrada é o Cloudflare Tunnel, aberto **de dentro para fora** pelos pods `cloudflared`.

## Fluxo de uma requisição

```
Navegador
 │ 1. DNS: app.leoeju.com.br → IPs anycast da Cloudflare (CNAME para o tunnel, com proxy)
 ▼
Cloudflare (borda mais próxima do usuário)
 │ 2. http:// → 301 para https://  (Always Use HTTPS)
 │ 3. TLS 1.2/1.3 com certificado da Cloudflare; TLS 1.0/1.1 recusados
 │ 4. Regra do tunnel: hostname app.leoeju.com.br → http://keycloak.keycloak.svc:8080
 ▼
Tunnel (conexões abertas pelo cloudflared, cifradas, saída para a porta 7844)
 ▼
Pod cloudflared (namespace cloudflared, 2 réplicas)
 │ 5. Service keycloak:8080 → um dos pods prontos (readiness)
 ▼
Pod Keycloak :8080 (2 réplicas, nós diferentes, PDB)
 │ 6. confia em X-Forwarded-*, hostname fixo (KC_HOSTNAME)
 │ 7. Secrets (ESO) ─── Cloud SQL 10.40.0.3 (TLS, peering)
 └──── cache Infinispan ↔ outra réplica
```

1. **DNS:** o registro `app` é um CNAME para `<id-do-tunnel>.cfargotunnel.com`, com proxy ligado. O usuário só enxerga IPs da Cloudflare.
2. **Redirect:** acessos por `http://` recebem 301 para `https://` na própria Cloudflare.
3. **TLS:** termina na Cloudflare, com certificado emitido e renovado por ela. TLS mínimo 1.2 e TLS 1.3 ligados (configuração da zona, em Terraform).
4. **Proteções de borda:** regra de WAF, rate limit de login e, para `/admin` e `/realms/master`, o Cloudflare Access (login por e-mail antes de chegar ao Keycloak). Ver [security.md](security.md).
5. **Roteamento:** a configuração do tunnel (Terraform) manda `app.leoeju.com.br` para o Service do Keycloak. Qualquer outro hostname recebe 404.
6. **Tunnel:** cada pod `cloudflared` mantém 4 conexões de saída com 2 datacenters da Cloudflare. A Cloudflare entrega as requisições por essas conexões já abertas; por isso nada precisa estar exposto. O Service do Kubernetes só envia tráfego a pods do Keycloak que passam na readiness (`/health/ready`).
7. **Proxy e hostname:** o pod recebe HTTP do `cloudflared`. `X-Forwarded-Proto` informa que o acesso original foi HTTPS e `X-Forwarded-For` traz o IP do cliente (ver a limitação em [security.md](security.md#riscos-conhecidos)). `KC_HOSTNAME` fixa a URL usada nos tokens.
8. **Dados:** o Keycloak acessa o Cloud SQL por IP privado com TLS. As réplicas compartilham sessões pelo cache Infinispan; se uma cair, o usuário continua logado.

### Probes do Kubernetes

| Quem checa | O quê | Se falhar |
| --- | --- | --- |
| Keycloak: startup | Terminou de subir? | Espera até 10 min antes das outras probes |
| Keycloak: readiness | Pode receber tráfego? | Tira o pod do Service, sem reiniciar; o `cloudflared` deixa de enviar a ele |
| Keycloak: liveness | Está travado? | Reinicia o container |
| cloudflared: readiness/liveness (`/ready`) | Tem conexão ativa com a Cloudflare? | Sai do rodízio da Cloudflare / é reiniciado |

### Histórico: Load Balancer do Google (versão 1 da borda)

Até a migração para o tunnel, a entrada era um Ingress do GKE: IP estático global, Load Balancer HTTP(S) com `ManagedCertificate`, redirect pelo `FrontendConfig`, health check em `:9000/health/ready` pelo `BackendConfig`, NEG (entrega direto no pod) e sticky session por cookie. Os manifestos estão no histórico do git (`k8s/ingress/`, commit `09b3ca5`). A troca eliminou o IP público, o Load Balancer e as regras de firewall de entrada no GCP.

## Componentes

| Componente | Onde roda | Papel |
| --- | --- | --- |
| Cloudflare (zona `leoeju.com.br`) | Cloudflare | DNS, TLS, redirect HTTPS, proteção de borda; configurada por Terraform |
| Cloudflare Tunnel `keycloak-gke` | Cloudflare | Canal entre a Cloudflare e o cluster; rotas definidas por Terraform |
| cloudflared | namespace `cloudflared` | Conector do tunnel: abre as conexões de saída e repassa as requisições ao Keycloak |
| VPC `keycloak-vpc` | GCP | Rede isolada do projeto, com sub-rede própria |
| Cloud NAT `keycloak-nat` | GCP | Saída para a internet dos nós privados |
| GKE `keycloak-gke` | GCP | Cluster Kubernetes que roda a aplicação e a observabilidade |
| Secret Manager | GCP | Guarda senhas e o token do tunnel fora do repositório |
| External Secrets Operator | namespace `external-secrets` | Lê o Secret Manager e cria `Secret` do Kubernetes |
| Keycloak | namespace `keycloak` | A aplicação: IAM, SSO, OIDC/SAML. StatefulSet com 2 réplicas. |
| Cloud SQL Postgres 17 | GCP (VPC gerenciada pelo Google, via peering) | Banco de dados do Keycloak, sem IP público |
| Prometheus + Alertmanager | namespace `monitoring` | Coleta métricas (ServiceMonitor, PodMonitor) e avalia alertas (PrometheusRule) |
| Loki + Alloy | namespace `monitoring` | Alloy lê os logs dos pods pela API e envia ao Loki, que os guarda por 7 dias |
| Grafana | namespace `monitoring` | Dashboards (como código) e consultas de métricas e logs; acesso por port-forward |

## Rede

| Faixa | CIDR | Uso |
| --- | --- | --- |
| Sub-rede principal | `10.10.0.0/20` | IPs dos nós (só privados) |
| `pods-range` | `10.20.0.0/16` | IPs dos pods (VPC-native) |
| `services-range` | `10.30.0.0/20` | IPs dos Services |
| `google-managed-services-range` | `10.40.0.0/16` | IPs privados do Cloud SQL (Private Service Access) |

O cluster é **VPC-native**: pods e services recebem IPs de faixas secundárias da própria sub-rede. Isso permite que recursos da VPC (como o Cloud SQL com IP privado) alcancem os pods diretamente, sem NAT.

### Nós privados e Cloud NAT

Nenhum nó tem IP público. A saída para a internet (imagens do Docker Hub e do Quay, `cloudflared` → Cloudflare na porta 7844) passa pelo **Cloud NAT** `keycloak-nat`, com o IP `34.66.237.213`. O NAT só deixa voltar a resposta do que saiu de dentro: ninguém de fora consegue iniciar conexão com os nós. As APIs do Google (Secret Manager, logging) são alcançadas pelo Private Google Access da sub-rede, sem passar pela internet.

| Pool | Nós | Uso | Service account |
| --- | --- | --- | --- |
| `keycloak-private-pool` | 2 × `e2-standard-2` | Keycloak, cloudflared, monitoring | `gke-nodes` (mínima) |
| `default-pool` | 1 × `e2-medium` | componentes de sistema do GKE | padrão do Compute (escopos restritos) |

### Private Service Access (Cloud SQL)

O Cloud SQL não roda dentro da VPC do projeto, e sim numa VPC gerenciada pelo Google. Para que ele tenha um IP privado alcançável pelos pods, as duas redes são conectadas por **VPC peering**:

```
VPC keycloak-vpc                          VPC do Google (gerenciada)
 ├── nós      10.10.0.0/20                 ┌──────────────────────┐
 ├── pods     10.20.0.0/16   ◄─peering─►   │ Cloud SQL 10.40.x.x  │
 └── services 10.30.0.0/20                 └──────────────────────┘
          faixa reservada para o Google: 10.40.0.0/16
```

A faixa `10.40.0.0/16` é reservada na VPC do projeto (`purpose = VPC_PEERING`) e não colide com as faixas de nós, pods e services. O peering é criado uma vez por VPC e serve a qualquer Cloud SQL futuro.

## Namespaces

| Namespace | Conteúdo |
| --- | --- |
| `keycloak` | Keycloak e seus Services |
| `cloudflared` | Conector do Cloudflare Tunnel |
| `external-secrets` | External Secrets Operator |
| `monitoring` | Prometheus, Alertmanager, Grafana, Loki, Alloy |
| `kube-system` | Componentes internos do GKE (criado pelo Google) |

Veja [k8s.md](k8s.md) para o porquê dessa separação.
