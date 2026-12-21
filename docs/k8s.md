# Kubernetes

Como os recursos dentro do cluster são organizados e instalados. Os manifestos ficam em `k8s/`.

## Namespaces

Namespace é uma divisão lógica dentro do cluster. O cluster é um só, mas cada namespace tem seus próprios recursos e regras.

| Namespace | Conteúdo |
| --- | --- |
| `keycloak` | Aplicação |
| `external-secrets` | External Secrets Operator |
| `cloudflared` | Conector do Cloudflare Tunnel |
| `monitoring` | Observabilidade (ver [observability.md](observability.md)) |

Por que separar:

- **Organização:** `kubectl get pods -n keycloak` mostra só a aplicação.
- **Segurança:** NetworkPolicy, RBAC, Secrets e Pod Security Standards são aplicados por namespace. Um `Secret` do namespace `keycloak` não é visível de `monitoring`.
- **Limites:** `ResourceQuota` impede que a observabilidade consuma os recursos da aplicação.
- **Limpeza:** `kubectl delete namespace <nome>` remove tudo de uma vez.

> Namespace não é isolamento físico. Pods de namespaces diferentes podem rodar no mesmo nó e, por padrão, se comunicam livremente. O isolamento de rede vem das NetworkPolicies (ver [security.md](security.md)).

Os namespaces são declarados em `k8s/namespaces.yaml`, com o nível de **Pod Security Standards** de cada um:

```bash
kubectl apply -f k8s/namespaces.yaml
kubectl get ns -L pod-security.kubernetes.io/enforce
```

| Namespace | `enforce` | Observação |
| --- | --- | --- |
| `keycloak` | `restricted` | pods já endurecidos (não-root, sem capabilities, seccomp) |
| `cloudflared` | `restricted` | idem |
| `external-secrets` | `restricted` | o chart já atende |
| `default` | `restricted` | nada do projeto roda ali; impede pods improvisados como root |
| `monitoring` | `privileged` (`warn`/`audit` em `restricted`) | exceção: o node-exporter precisa de `hostNetwork`, `hostPID` e `hostPath` |

O PSS é aplicado pelo próprio Kubernetes no momento em que o pod é **criado**: pods fora do padrão são recusados com `violates PodSecurity "restricted:v1.36"`. A versão fica fixada (`enforce-version: v1.36`) para um upgrade do cluster não trazer regras novas sem revisão. Teste:

```bash
kubectl run pss-test -n keycloak --image=nginx --dry-run=server   # Forbidden
kubectl run pss-test -n monitoring --image=nginx --dry-run=server # só Warning
```

Pods de teste no `default` precisam respeitar o `restricted` (ver o `np-test` em [NetworkPolicies](#networkpolicies)).

## Instalação dos charts Helm

`scripts/helm-install.sh` instala ou atualiza, na ordem certa e com versões fixadas, os quatro charts do projeto:

| Ordem | Componente | Chart | Versão | Pré-requisito que o script aplica antes |
| --- | --- | --- | --- | --- |
| 1 | `eso` | `external-secrets/external-secrets` | 3.0.0 | `k8s/namespaces.yaml` (namespaces com PSS) |
| 2 | `prometheus` | `prometheus-community/kube-prometheus-stack` | 96.9.1 | `ClusterSecretStore` e `ExternalSecret` `grafana-admin` (o Grafana não sobe sem a senha) |
| 3 | `loki` | `grafana-community/loki` | 22.6.0 | — |
| 4 | `alloy` | `grafana/alloy` | 1.17.0 | — |

```bash
scripts/helm-install.sh --dry-run        # valida tudo no servidor, sem alterar nada
scripts/helm-install.sh                  # instala/atualiza tudo (pede confirmação)
scripts/helm-install.sh loki alloy       # só os componentes escolhidos
scripts/helm-install.sh --yes            # sem confirmação
```

- **Idempotente:** usa `helm upgrade --install`; o mesmo comando serve para a primeira instalação e para aplicar mudanças nos `values.yaml`.
- **Proteção de contexto:** recusa rodar se o contexto do `kubectl` não for o do cluster `keycloak-gke` (`EXPECTED_CONTEXT` muda o padrão).
- **Espera cada etapa:** `--wait` no Helm e `kubectl wait` nos recursos do ESO, para o passo seguinte não falhar por ordem.
- **Fora do script:** o que não é Helm (Keycloak, cloudflared, NetworkPolicies, ServiceMonitor, dashboards, alertas) continua com `kubectl apply`, nas seções abaixo.

## External Secrets Operator (ESO)

O ESO busca segredos no GCP Secret Manager e cria `Secret` do Kubernetes automaticamente.

```
Pod do ESO (service account "external-secrets")
  → Workload Identity: o GKE prova ao Google a identidade do pod
  → IAM do Google confere a role secretAccessor
  → Secret Manager entrega o segredo
  → ESO cria/atualiza o Secret no namespace de destino
```

### Instalação

Todos os charts Helm do projeto são instalados pelo `scripts/helm-install.sh` (ver [Instalação dos charts Helm](#instalação-dos-charts-helm)). Para só o ESO:

```bash
scripts/helm-install.sh eso
```

O script roda `helm upgrade --install external-secrets external-secrets/external-secrets --namespace external-secrets --version 3.0.0 --set installCRDs=true` e, em seguida, aplica o `ClusterSecretStore` e espera ele ficar `Ready`.

- `--set installCRDs=true` instala os CRDs, que ensinam o Kubernetes a entender `ExternalSecret` e `ClusterSecretStore`.
- A versão é fixada para que a instalação seja reprodutível.

Conferir:

```bash
kubectl get pods -n external-secrets           # 3 pods Running: controller, webhook, cert-controller
kubectl get crds | grep external-secrets
kubectl get serviceaccount -n external-secrets # deve existir "external-secrets"
```

### Permissão

A permissão para ler o Secret Manager é dada pelo Terraform (`infrastructure/terraform/secrets.tf`) diretamente à service account `external-secrets` do namespace `external-secrets`, via Workload Identity. Não existe chave JSON.

### ClusterSecretStore

`k8s/external-secrets/cluster-secret-store.yaml` diz ao ESO de onde buscar os segredos. O prefixo `Cluster` faz com que ele valha para todos os namespaces.

```bash
kubectl apply -f k8s/external-secrets/cluster-secret-store.yaml
kubectl get clustersecretstore   # READY deve ser True
```

O manifesto não tem bloco `auth`: o ESO usa a identidade do próprio pod.

### ExternalSecrets do Keycloak

Ficam em `k8s/keycloak/`, junto da aplicação que os usa. Todos os valores são criados pelo Terraform no Secret Manager.

`keycloak-db-external-secret.yaml` cria o Secret `keycloak-db`:

```
Secret Manager                    Secret "keycloak-db" (namespace keycloak)
keycloak-db-host       ──────►    ├── host       (IP privado do Cloud SQL)
keycloak-db-name       ──────►    ├── name       (banco "keycloak")
keycloak-db-username   ──────►    ├── username
keycloak-db-password   ──────►    └── password
```

`keycloak-admin-external-secret.yaml` cria o Secret `keycloak-admin`:

```
keycloak-admin-password ─────►    Secret "keycloak-admin" └── password
```

Ambos usam `refreshInterval: 1h`: o Keycloak só lê essas variáveis quando o pod inicia, então sincronizar com mais frequência não traria benefício.

Para conferir sem exibir valores:

```bash
kubectl get externalsecret -n keycloak            # STATUS SecretSynced, READY True
kubectl describe secret keycloak-db -n keycloak   # mostra só nome e tamanho das chaves
```

- `secretKey` é o nome da chave dentro do Secret do Kubernetes. `remoteRef.key` é o nome do segredo no Secret Manager.
- `creationPolicy: Owner`: apagar o ExternalSecret apaga o Secret junto.
- O arquivo não contém valores, só referências. Pode ser versionado.
- Os valores de um Secret do Kubernetes ficam em base64, que é codificação e não criptografia. Quem pode ler Secrets precisa ser controlado por RBAC.

O Keycloak consome o Secret assim:

```yaml
- name: KC_DB_PASSWORD
  valueFrom:
    secretKeyRef:
      name: keycloak-db   # o Secret
      key: password       # a chave dentro dele
```

## Keycloak

Manifesto em `k8s/keycloak/keycloak.yaml`. Nenhuma senha fica no arquivo.

### Recursos

| Recurso | Função |
| --- | --- |
| Service `keycloak` (8080) | Tráfego HTTP. Destino do `cloudflared`. |
| Service `keycloak-management` (9000) | Health e métricas. Só acessível dentro do cluster (Prometheus). |
| Service `keycloak-discovery` (headless) | Nome DNS fixo por pod; exigido pelo StatefulSet |
| StatefulSet `keycloak` | 2 réplicas, imagem `quay.io/keycloak/keycloak:26.8.3` |
| PodDisruptionBudget `keycloak` | `minAvailable: 1`: manutenções planejadas nunca derrubam as 2 réplicas juntas |
| ServiceMonitor `keycloak` (`keycloak-servicemonitor.yaml`) | Diz ao Prometheus para coletar `/metrics` do Service `keycloak-management` a cada 30s |

Por que StatefulSet e não Deployment: o rolling update reinicia um pod por vez, na ordem, sem perder as sessões guardadas no cache distribuído (Infinispan).

### Configuração (variáveis de ambiente)

| Grupo | Variáveis | Origem |
| --- | --- | --- |
| Admin inicial | `KC_BOOTSTRAP_ADMIN_USERNAME=admin`, `KC_BOOTSTRAP_ADMIN_PASSWORD` | Senha do Secret `keycloak-admin` |
| Banco | `KC_DB=postgres`, `KC_DB_URL_HOST`, `KC_DB_URL_DATABASE`, `KC_DB_USERNAME`, `KC_DB_PASSWORD` | Secret `keycloak-db` |
| Banco | `KC_DB_URL_PROPERTIES=?sslmode=require` | Fixo: o Cloud SQL só aceita TLS |
| Banco | `KC_DB_POOL_MAX_SIZE=10` | Fixo: 2 réplicas × 10 = 20 conexões, abaixo do limite de 50 |
| Hostname | `KC_HOSTNAME=https://app.leoeju.com.br` | URL pública usada em tokens e redirects |
| Proxy | `KC_HTTP_ENABLED=true`, `KC_PROXY_HEADERS=xforwarded` | O TLS termina na Cloudflare; o Keycloak confia nos headers `X-Forwarded-*` |
| Observabilidade | `KC_HEALTH_ENABLED`, `KC_METRICS_ENABLED`, `KC_EVENT_METRICS_USER_ENABLED`, `KC_EVENT_METRICS_USER_TAGS=realm,clientId`, `KC_HTTP_METRICS_HISTOGRAMS_ENABLED`, `KC_HTTP_METRICS_SLOS=250,500,1000`, `KC_CACHE_METRICS_HISTOGRAMS_ENABLED`, `KC_LOG_CONSOLE_OUTPUT=json` | Fixo. Detalhes em [observability.md](observability.md) |
| Cache | `KC_CACHE=ispn`, `KC_CACHE_EMBEDDED_NETWORK_BIND_ADDRESS=$(POD_IP)` | Cluster Infinispan entre as réplicas (portas 7800/57800) |

### Probes

| Probe | Caminho (porta 9000) | Comportamento |
| --- | --- | --- |
| Startup | `/health/started` | Até 10 min (120 × 5 s) para a primeira subida, que cria as tabelas no banco |
| Readiness | `/health/ready` | Inclui o check do banco. Falhou: o pod sai do Service, sem reiniciar. |
| Liveness | `/health/live` | Falhou 3 vezes: o container é reiniciado |

### Hardening

- `runAsNonRoot`, UID/GID 1000, `seccompProfile: RuntimeDefault`
- `allowPrivilegeEscalation: false`, todas as capabilities removidas
- `automountServiceAccountToken: false`: o pod não tem credencial da API do Kubernetes
- `topologySpreadConstraints` por `kubernetes.io/hostname` com `DoNotSchedule`: no máximo 1 réplica por nó
- Requests 500m/1250Mi e limits 2 CPU/1500Mi. 1250Mi é o mínimo recomendado pelo Keycloak e deixa espaço nos nós para a observabilidade.

### Deploy e verificação

```bash
kubectl apply -f k8s/keycloak/keycloak.yaml --dry-run=server   # valida sem criar
kubectl apply -f k8s/keycloak/keycloak.yaml
kubectl get pods -n keycloak -o wide    # 2 pods 1/1, em nós diferentes
```

A primeira subida leva de 2 a 4 minutos. Os logs (JSON) devem mostrar `Listening on: http://0.0.0.0:8080`, `Management interface listening on http://0.0.0.0:9000` e `ISPN000094: Received new cluster view` com 2 membros.

```bash
kubectl port-forward -n keycloak svc/keycloak-management 9000:9000
curl -s localhost:9000/health/ready       # {"status": "UP", ...}
curl -s localhost:9000/metrics | head
```

A configuração de realms, admin e usuários foi feita pelo console do Keycloak.

## Cloudflare Tunnel (cloudflared)

Manifestos em `k8s/cloudflared/`. O tunnel, suas rotas e o DNS são criados pelo Terraform (`cloudflare.tf`); no cluster roda só o conector.

| Recurso | Arquivo | Função |
| --- | --- | --- |
| ExternalSecret `cloudflared-token` | `cloudflared-token-external-secret.yaml` | Cria o Secret com o token do tunnel (segredo `cloudflared-tunnel-token` do Secret Manager) |
| Deployment `cloudflared` | `cloudflared.yaml` | 2 réplicas de `cloudflare/cloudflared:2026.12.2`, uma por nó quando possível |
| PodDisruptionBudget `cloudflared` | `cloudflared.yaml` | `minAvailable: 1`: manutenções nunca derrubam os 2 conectores juntos |
| PodMonitor `cloudflared` | `cloudflared.yaml` | Prometheus coleta `/metrics` (porta 2000) a cada 30s |

Detalhes do Deployment:

- **Argumentos:** `tunnel --no-autoupdate --metrics=0.0.0.0:2000 run`. O token vem da variável `TUNNEL_TOKEN`. `--no-autoupdate`: a versão é controlada pela tag da imagem, não pelo próprio binário.
- **Probes:** readiness e liveness em `/ready`, que só responde `200` quando há conexão ativa com a Cloudflare.
- **Hardening:** UID 65532 (não-root), filesystem somente leitura, sem escalada de privilégio, todas as capabilities removidas, seccomp `RuntimeDefault`, sem token da API do Kubernetes.
- **Recursos:** requests 20m/64Mi, limit de memória 256Mi.

Namespace próprio para permitir uma NetworkPolicy simples: só o namespace `cloudflared` alcança a porta 8080 do Keycloak.

```bash
kubectl create namespace cloudflared
kubectl apply -f k8s/cloudflared/cloudflared-token-external-secret.yaml
kubectl get externalsecret -n cloudflared            # SecretSynced, READY True
kubectl apply -f k8s/cloudflared/cloudflared.yaml
kubectl get pods -n cloudflared -o wide              # 2 pods 1/1, em nós diferentes
kubectl logs -n cloudflared deploy/cloudflared | grep "Registered tunnel connection"
```

Cada pod registra 4 conexões (`connIndex=0..3`) com 2 datacenters da Cloudflare. No painel (Zero Trust → Networks → Tunnels), o `keycloak-gke` aparece como **Healthy**.

Verificação de ponta a ponta:

```bash
curl -I http://app.leoeju.com.br     # 301 → https://
curl -s https://app.leoeju.com.br/realms/demo/.well-known/openid-configuration | grep -o '"issuer":"[^"]*"'
```

## NetworkPolicies

Firewall entre pods, por label. Só funcionam porque o cluster usa o Dataplane V2; antes dele, os objetos eram aceitos e ignorados.

| Namespace | Política | Libera |
| --- | --- | --- |
| `keycloak` | `default-deny-ingress` | nada: base que bloqueia toda entrada |
| `keycloak` | `allow-http-from-cloudflared` | pods `app=cloudflared` do namespace `cloudflared` → 8080 |
| `keycloak` | `allow-metrics-from-prometheus` | Prometheus (`monitoring`) → 9000 |
| `keycloak` | `allow-cache-between-replicas` | Keycloak ↔ Keycloak → 7800 e 57800 (JGroups/Infinispan) |
| `cloudflared` | `default-deny-ingress` | nada |
| `cloudflared` | `allow-metrics-from-prometheus` | Prometheus (`monitoring`) → 2000 |

Pontos de atenção:

- Um pod selecionado por qualquer política de Ingress fica isolado: só entra o que alguma política libera. Por isso todas as regras de um namespace ficam num arquivo só e são aplicadas juntas.
- `namespaceSelector` e `podSelector` no **mesmo item** de `from` significam "E" (pod X no namespace Y); em itens separados, "OU".
- Probes do kubelet e `kubectl port-forward` não são afetados (tráfego do próprio nó).
- Só a entrada é filtrada. Egress fica planejado (ver [security.md](security.md)).

```bash
kubectl apply -f k8s/keycloak/keycloak-networkpolicies.yaml -f k8s/cloudflared/cloudflared-networkpolicies.yaml

# Teste negativo: pod qualquer não alcança o Keycloak (espera timeout, exit 28)
# (com o default em PSS restricted, o pod precisa do securityContext completo)
kubectl run np-test --rm -i --restart=Never --image=curlimages/curl \
  --overrides='{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":100,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"np-test","image":"curlimages/curl","args":["curl","-s","-m","5","-o","/dev/null","-w","%{http_code}\\n","http://keycloak.keycloak.svc.cluster.local:8080/realms/demo"],"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}'

# Cluster Infinispan se reformou com a política ativa: espera "(2)"
kubectl rollout restart statefulset/keycloak -n keycloak
kubectl logs -n keycloak keycloak-0 | grep -o 'ISPN000094[^"]*' | tail -1
```

### Ingress do GKE (versão anterior, removida)

A primeira versão da entrada usava Ingress do GKE com `ManagedCertificate`, `FrontendConfig` (redirect HTTPS e SSL policy), `BackendConfig` (health check em 9000 e sticky session) e NEG. Foi removida na migração para o tunnel; os manifestos estão no histórico do git (`k8s/ingress/`).

## Monitoring

Namespace `monitoring`. Instalado com Helm a partir de `observability/`, com exceção do segredo do Grafana:

| Recurso | Arquivo | Função |
| --- | --- | --- |
| ExternalSecret `grafana-admin` | `k8s/monitoring/grafana-admin-external-secret.yaml` | Cria o Secret com `admin-user` e `admin-password` (do Secret Manager) via `target.template` |
| Release `kube-prometheus-stack` | `observability/prometheus/values.yaml` | Prometheus, Alertmanager, Grafana, operator, kube-state-metrics, node-exporter |
| Release `loki` | `observability/loki/values.yaml` | Armazenamento de logs |
| Release `alloy` | `observability/alloy/values.yaml` | Coleta de logs |
| ConfigMaps `dashboard-keycloak-*` | `observability/grafana/` (kustomize) | Dashboards do Grafana |
| PrometheusRule `keycloak-alerts` | `observability/prometheus/keycloak-alerts.yaml` | Alertas do Keycloak |

O ExternalSecret precisa existir antes do `helm install` do kube-prometheus-stack: sem o Secret, o pod do Grafana não sobe. Ordem de instalação e detalhes em [observability.md](observability.md).
