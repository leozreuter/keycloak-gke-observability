# Observabilidade

Como o Keycloak e o cluster são monitorados: métricas, logs, dashboards e alertas. Tudo fica no namespace `monitoring` e é definido como código em `observability/`.

## Stack

| Pilar                | Ferramenta                                                                                     | Versão (chart / app)                     | Configuração                                    |
| -------------------- | ---------------------------------------------------------------------------------------------- | ---------------------------------------- | ----------------------------------------------- |
| Métricas             | `kube-prometheus-stack` (Prometheus, Alertmanager, Grafana, kube-state-metrics, node-exporter) | 96.9.1 / v0.96.0                         | `observability/prometheus/values.yaml`          |
| Logs (armazenamento) | Loki, modo Monolithic                                                                          | `grafana-community/loki` 22.6.0 / 3.7.11 | `observability/loki/values.yaml`                |
| Logs (coleta)        | Grafana Alloy                                                                                  | `grafana/alloy` 1.17.0 / v1.23.0         | `observability/alloy/values.yaml`               |
| Dashboards           | Grafana + sidecar de dashboards                                                                | (parte do kube-prometheus-stack)         | `observability/grafana/`                        |
| Alertas              | PrometheusRule + Alertmanager                                                                  | (parte do kube-prometheus-stack)         | `observability/prometheus/keycloak-alerts.yaml` |

```
Keycloak :9000/metrics ──(ServiceMonitor, 30s)──▶ Prometheus ──▶ regras de alerta ──▶ Alertmanager
pods (stdout) ──▶ API do Kubernetes ──▶ Alloy ──▶ Loki
                                         Prometheus + Loki ──▶ Grafana (dashboards, Explore)
```

## Configuração no Keycloak

| Variável                                    | Efeito                                                                                 |
| ------------------------------------------- | -------------------------------------------------------------------------------------- |
| `KC_HEALTH_ENABLED=true`                    | `/health/live`, `/health/ready`, `/health/started` na porta 9000                       |
| `KC_METRICS_ENABLED=true`                   | `/metrics` na porta 9000 (formato Prometheus)                                          |
| `KC_EVENT_METRICS_USER_ENABLED=true`        | Contador `keycloak_user_events_total` de eventos de usuário (login, logout, registro…) |
| `KC_EVENT_METRICS_USER_TAGS=realm,clientId` | Labels `realm` e `client_id` no contador de eventos                                    |
| `KC_HTTP_METRICS_HISTOGRAMS_ENABLED=true`   | Buckets de latência HTTP, necessários para calcular p95/p99                            |
| `KC_HTTP_METRICS_SLOS=250,500,1000`         | Buckets extras em 250 ms, 500 ms e 1 s, alinhados aos limites usados nos alertas       |
| `KC_CACHE_METRICS_HISTOGRAMS_ENABLED=true`  | Histogramas de latência dos caches Infinispan                                          |
| `KC_LOG_CONSOLE_OUTPUT=json`                | Logs em JSON: campos (`level`, `loggerName`, `message`) filtráveis no Loki             |

A porta 9000 não é exposta: o tunnel só encaminha para a porta 8080. Só o Prometheus, dentro do cluster, alcança `/metrics`.

## Métricas

### kube-prometheus-stack

Escolhas relevantes no `values.yaml`:

| Configuração                        | Valor              | Por quê                                                                                                           |
| ----------------------------------- | ------------------ | ----------------------------------------------------------------------------------------------------------------- |
| `coreDns`, `kubeDns`                | desligados         | O kube-dns do GKE não expõe as portas de métricas 10054/10055; as métricas de DNS vão para o Cloud Monitoring     |
| `*SelectorNilUsesHelmValues: false` | —                  | O Prometheus aceita ServiceMonitors e PrometheusRules de qualquer release e namespace, não só os do próprio chart |
| `scrapeInterval`                    | 30s                | Resolução suficiente, com metade do volume de 15s                                                                 |
| `retention` / `retentionSize`       | 7d / 8GB           | Cabe no disco de 10Gi com folga                                                                                   |
| Grafana `persistence`               | desligada          | Dashboards e datasources vêm do código; nada é configurado à mão                                                  |
| Grafana `additionalDataSources`     | Loki (`uid: loki`) | Datasource de logs como código                                                                                    |

Instalação:

```bash
scripts/helm-install.sh prometheus
```

O script aplica antes o `ExternalSecret` `grafana-admin` e espera o Secret existir, e então roda `helm upgrade --install kube-prometheus-stack prometheus-community/kube-prometheus-stack --version 96.9.1 --namespace monitoring -f observability/prometheus/values.yaml`. Detalhes em [k8s.md](k8s.md#instalação-dos-charts-helm).

### Coleta do cloudflared

O `PodMonitor` em `k8s/cloudflared/cloudflared.yaml` coleta `/metrics` (porta 2000) dos 2 conectores: requisições, erros e conexões ativas com a Cloudflare (métricas `cloudflared_*`).

### Coleta do Keycloak

`k8s/keycloak/keycloak-servicemonitor.yaml` seleciona o Service `keycloak-management` (labels `app=keycloak`, `component=management`) e coleta `/metrics` na porta `management` a cada 30s. Job no Prometheus: `keycloak-management`, um alvo por pod.

```bash
kubectl apply -f k8s/keycloak/keycloak-servicemonitor.yaml
# Prometheus → Status → Targets: serviceMonitor/keycloak/keycloak/0 com 2/2 up
```

### Métricas principais

| Grupo               | Métrica                                                                                           | Labels úteis                           |
| ------------------- | ------------------------------------------------------------------------------------------------- | -------------------------------------- |
| Eventos de usuário  | `keycloak_user_events_total`                                                                      | `realm`, `client_id`, `event`, `error` |
| HTTP                | `http_server_requests_seconds_count`, `_bucket`, `_sum`                                           | `method`, `status`, `outcome`, `uri`   |
| Banco (pool Agroal) | `agroal_active_count`, `agroal_available_count`, `agroal_awaiting_count`, `agroal_max_used_count` | `datasource`                           |
| JVM                 | `jvm_memory_used_bytes`, `jvm_memory_max_bytes`, `jvm_gc_*`, `jvm_threads_*`                      | `area`, `id`                           |
| Cache               | `cache_*`, `vendor_*`                                                                             | `cache`                                |

**Login com falha não é um evento separado.** Uma falha é `event="login"` com o label `error` preenchido (`invalid_user_credentials`, `user_not_found`, `user_temporarily_disabled`…). Sucesso é `event="login", error=""`.

```promql
# Logins com sucesso por minuto, por realm
sum by (realm) (rate(keycloak_user_events_total{event="login", error=""}[5m])) * 60

# Falhas por motivo
sum by (error) (rate(keycloak_user_events_total{event="login", error!=""}[5m])) * 60

# Latência p95, sem health checks e /metrics
histogram_quantile(0.95, sum by (le) (rate(http_server_requests_seconds_bucket{namespace="keycloak", uri!~"/health.*|/metrics"}[5m])))
```

## Logs

### Loki

Modo **Monolithic**: um pod (`loki-0`) com todos os componentes, guardando chunks e índice (TSDB, schema v13) num disco de 10Gi `standard`. Retenção de 7 dias pelo compactor. Desligados: gateway, caches (memcached), canary, testes e os componentes dos modos escaláveis.

Service: `http://loki.monitoring.svc.cluster.local:3100`.

### Alloy

Um pod (Deployment) que:

1. descobre os pods do cluster pela API do Kubernetes (`discovery.kubernetes`)
2. cria os labels `namespace`, `pod`, `container` e `app` (`discovery.relabel`)
3. lê os logs pela API, como um `kubectl logs` contínuo (`loki.source.kubernetes`)
4. nos logs do Keycloak, extrai o campo `level` do JSON como label (`loki.process`)
5. envia ao Loki (`loki.write`)

Por que só `level` vira label: cada combinação de labels é um fluxo separado no Loki. Labels com muitos valores (usuário, IP, realm) degradam o desempenho; esses campos são filtrados na consulta com `| json`.

Instalação:

```bash
scripts/helm-install.sh loki alloy
```

Loki 22.6.0 do repositório `grafana-community` e Alloy 1.17.0 do `grafana`, cada um com o seu `values.yaml`.

### Consultas LogQL

| Para ver                      | LogQL                                                                       |
| ----------------------------- | --------------------------------------------------------------------------- |
| Logs do Keycloak              | `{namespace="keycloak"}`                                                    |
| Avisos e erros                | `{namespace="keycloak", level=~"WARN\|ERROR"}`                              |
| Logins com falha              | `{namespace="keycloak"} \|= "LOGIN_ERROR"`                                  |
| Eventos, com campos separados | `{namespace="keycloak"} \| json \| loggerName="org.keycloak.events"`        |
| Erros por pod (gráfico)       | `sum by (pod) (count_over_time({namespace="keycloak", level="ERROR"}[5m]))` |

Uma falha de login aparece assim (campo `message`):

```
type="LOGIN_ERROR", realmName="demo", clientId="demo-app", userId="null",
ipAddress="<IP do cliente>", error="user_not_found", username="..."
```

## Dashboards

Carregados como código: os JSONs em `observability/grafana/dashboards/` viram ConfigMaps (kustomize `configMapGenerator`) com o label `grafana_dashboard: "1"`. O sidecar do Grafana encontra esse label em qualquer namespace e carrega os dashboards.

| Dashboard                                             | Origem                                                                                                 | Uso                                                                                          |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------- |
| **Keycloak - Visão geral** (`keycloak-overview.json`) | Criado para este projeto                                                                               | Resumo: réplicas, logins e falhas, golden signals, JVM, pool do banco, CPU. Filtro por realm |
| **Keycloak troubleshooting**                          | Oficial, [keycloak/keycloak-grafana-dashboard](https://github.com/keycloak/keycloak-grafana-dashboard) | Investigação: endpoints, caches, cluster Infinispan, banco                                   |
| **Keycloak capacity planning**                        | Oficial, mesmo repositório                                                                             | Custo de CPU por login, para dimensionamento                                                 |

Os dashboards oficiais usam o marcador `${DS_PROMETHEUS}`, que o Grafana só preenche na tela de Import. Ele foi trocado por `prometheus`, o uid do datasource:

```bash
sed -i 's/${DS_PROMETHEUS}/prometheus/g' observability/grafana/dashboards/keycloak-{troubleshooting,capacity-planning}.json
```

Aplicação:

```bash
kubectl apply -k observability/grafana --server-side
```

`--server-side` é necessário: o dashboard de troubleshooting tem ~200 KB, e o `kubectl apply` comum guarda uma cópia do objeto numa annotation limitada a 256 KB.

Como o Grafana não tem disco, **alterações feitas na tela se perdem ao reiniciar o pod**. Para mudar um dashboard: editar na tela → Export → Export as JSON → substituir o arquivo no repositório → aplicar.

### Painéis da Visão geral

| Linha          | Painéis                                                                       |
| -------------- | ----------------------------------------------------------------------------- |
| Resumo         | Réplicas no ar · Logins com sucesso/min · Logins com falha/min · Latência p95 |
| Logins         | Sucesso × falha por realm · Falhas por motivo                                 |
| Golden signals | Requisições/s por status HTTP · Latência p50/p95/p99                          |
| Saturação      | Heap da JVM (usado × máximo) · Pool de conexões com o banco · CPU dos pods    |

## O que é monitorado

| Grupo               | Sinais                                                                              | Onde                                                    |
| ------------------- | ----------------------------------------------------------------------------------- | ------------------------------------------------------- |
| Disponibilidade     | Réplicas respondendo, alvos `up`                                                    | Visão geral, alerta `KeycloakDown`                      |
| Golden signals      | Requisições/s, taxa de 5xx, latência p50/p95/p99, saturação                         | Visão geral, alertas                                    |
| Segurança e negócio | Logins com sucesso e falha por realm e client, motivo da falha, IP de origem (logs) | Visão geral, Loki, alerta `KeycloakLoginFailureSpike`   |
| JVM                 | Heap, GC, threads                                                                   | Visão geral, troubleshooting, alerta `KeycloakHeapHigh` |
| Banco               | Pool Agroal: ativas, disponíveis, aguardando                                        | Visão geral, alerta `KeycloakDBPoolExhausted`           |
| Cache Infinispan    | Tamanho, hits, latência, membros do cluster                                         | Troubleshooting                                         |
| Kubernetes          | CPU e memória de pods e nós, restarts, réplicas, discos                             | Dashboards e regras padrão do kube-prometheus-stack     |

## Alertas

### Regras do Keycloak

Em `observability/prometheus/keycloak-alerts.yaml` (PrometheusRule `keycloak-alerts`, namespace `monitoring`):

| Alerta                      | Condição                                          | `for` | Severidade |
| --------------------------- | ------------------------------------------------- | ----- | ---------- |
| `KeycloakDown`              | Nenhum alvo `keycloak-management` up (ou ausente) | 2m    | critical   |
| `KeycloakLoginFailureSpike` | Mais de 20 falhas de login em 5 min, por realm    | 1m    | warning    |
| `KeycloakHighErrorRate`     | Mais de 5% de respostas 5xx                       | 5m    | warning    |
| `KeycloakHighLatency`       | p95 acima de 1s                                   | 10m   | warning    |
| `KeycloakHeapHigh`          | Heap acima de 90%, por pod                        | 10m   | warning    |
| `KeycloakDBPoolExhausted`   | Requisições esperando conexão do pool             | 5m    | warning    |

Detalhes que evitam falsos positivos:

- **`uri!~"/health.*|/metrics"`** nas regras de HTTP: o `/health/ready` responde `503` enquanto o pod sobe. Sem o filtro, cada restart contaria como erro 5xx.
- **`jvm_memory_max_bytes > 0`** na regra de heap: as áreas Eden e Survivor do G1 informam máximo `-1` (sem limite próprio) e distorceriam a conta.
- **`for`**: a condição precisa se manter pelo período inteiro; picos isolados não disparam.

Pod reiniciando em loop já é coberto pela regra padrão `KubePodCrashLooping`.

```bash
kubectl apply --dry-run=server -f observability/prometheus/keycloak-alerts.yaml   # o operator valida o PromQL
kubectl apply -f observability/prometheus/keycloak-alerts.yaml
```

O `Watchdog` fica sempre disparando de propósito: é o sinal de "o sistema de alertas está vivo". Se ele parar, quem quebrou foi o monitoramento.

### Notificação

O Alertmanager está instalado, mas sem destino de notificação. Os alertas ficam visíveis no Prometheus (`/alerts`), no Grafana (Alerting → Alert rules) e no Alertmanager. Próximo passo: receiver de Slack ou e-mail, com o webhook no Secret Manager entregue via ESO.

## Acesso

Nenhuma interface de observabilidade é exposta na internet. O acesso é por port-forward, que exige credenciais do cluster:

```bash
# Grafana: usuário admin
gcloud secrets versions access latest --secret=grafana-admin-password
kubectl port-forward -n monitoring svc/kube-prometheus-stack-grafana 3000:80

# Prometheus (targets, alertas)
kubectl port-forward -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090

# Alertmanager
kubectl port-forward -n monitoring svc/kube-prometheus-stack-alertmanager 9093:9093
```

O port-forward cai quando o pod de destino reinicia (por exemplo, depois de um `helm upgrade`). Basta rodar de novo.

## Recursos

| Componente                                                | Requests       | Limit de memória | Disco           |
| --------------------------------------------------------- | -------------- | ---------------- | --------------- |
| Prometheus                                                | 200m / 768Mi   | 1536Mi           | 10Gi `standard` |
| Grafana                                                   | 100m / 256Mi   | 512Mi            | —               |
| Loki                                                      | 100m / 256Mi   | 768Mi            | 10Gi `standard` |
| Alloy                                                     | 50m / 128Mi    | 384Mi            | `emptyDir`      |
| Operator, Alertmanager, kube-state-metrics, node-exporter | 20m a 50m cada | 64Mi a 256Mi     | —               |

## Teste de carga (k6)

Script em `scripts/k6/keycloak-login.js`, executado com `make` a partir de `scripts/` (imagem `grafana/k6:2.4.0`, sem instalar nada).

### Cenário

Cada usuário virtual (VU) repete: **login** (`POST /token`, grant `password`) → **userinfo** → **refresh** → **logout**, com 1 s de pausa entre as etapas. 10% das iterações tentam logar com um usuário inexistente, simulando um atacante.

| Configuração | Valor                                                                         |
| ------------ | ----------------------------------------------------------------------------- |
| Rampa        | 0 → 5 VUs em 2 min, → 10 VUs em 4 min, → 0 em 2 min (8 min)                   |
| Client       | `k6-loadtest` no realm `demo`: público, só _Direct access grants_             |
| Usuário      | `usuario-teste`; senha via variável de ambiente (`read -s`), nunca no arquivo |
| Thresholds   | erros inesperados < 1%, checks > 99%, login p95 < 1 s, userinfo p95 < 300 ms  |

O grant `password` é usado só no teste: ele faz o login com uma chamada de API e exercita a parte cara do login real (verificação da senha). Ele fica num client dedicado, separado do `demo-app`, por dois motivos: o client real não ganha um caminho de teste de senhas pela API, e o tráfego sintético é separável nos dashboards por `client_id="k6-loadtest"`. Depois do teste, _Direct access grants_ é desligado.

```bash
cd scripts
read -rs KC_PASSWORD && export KC_PASSWORD
export KC_URL=https://app.leoeju.com.br
make smoke-k6   # 1 VU, 3 iterações, sem falhas propositais
make run-k6     # cenário completo
```

### Resultados (21/12/2026)

Do lado do cliente (k6, a partir do Brasil):

| Métrica     | Valor                                               |
| ----------- | --------------------------------------------------- |
| Iterações   | 721 (655 logins completos, 66 tentativas inválidas) |
| Requisições | 2686, **0% de erro** inesperado                     |
| Checks      | 3341, **100%** ok                                   |
| Login       | mediana 278 ms, **p95 387 ms**, máx. 2,17 s         |
| Userinfo    | mediana 180 ms, p95 244 ms                          |

Do lado do servidor (Prometheus, durante o teste):

| Métrica                                 | Pico                                                                                                         |
| --------------------------------------- | ------------------------------------------------------------------------------------------------------------ |
| Logins com sucesso                      | 2,5/s                                                                                                        |
| Latência p95 do `/token` no Keycloak    | ~300 ms (média de 106 ms)                                                                                    |
| Latência p95 do `/userinfo` no Keycloak | 24 ms                                                                                                        |
| CPU por pod                             | 0,24 vCPU (request 0,5, limit 2), sem throttling                                                             |
| Heap                                    | 27%                                                                                                          |
| Pool do banco                           | máximo de 5 conexões usadas de 10 por pod, **0 em espera**                                                   |
| Restarts                                | 0                                                                                                            |
| Alerta                                  | `KeycloakLoginFailureSpike` (realm `demo`) disparou com as tentativas inválidas e voltou a _Inactive_ depois |

### Leitura

- **Rede × servidor:** o userinfo leva 24 ms no Keycloak e 244 ms no k6. A diferença (~200 ms) é a rede do Brasil até `us-central1`, mais TLS e Load Balancer. A latência que o usuário sente depende mais da distância do que do Keycloak; por isso o dashboard (servidor) e o k6 (cliente) contam histórias diferentes e complementares.
- **Login é a operação cara:** o `/token` com senha é ~4× mais lento que o userinfo no servidor, por causa do hash da senha (PBKDF2), que é lento de propósito.
- **Sem gargalo nessa carga:** CPU, heap e pool do banco ficaram longe dos limites, e nenhuma requisição esperou conexão com o Cloud SQL. 10 VUs são uma carga moderada para este ambiente.
- **O máximo de 2,17 s** é isolado (p95 de 387 ms). Provavelmente o aquecimento da JVM no início da rampa ou uma pausa de GC.
- **Projeção (não medida):** ~0,45 vCPU para 2,5 logins/s nos dois pods, com o ciclo completo. Se a relação fosse linear, os 2 pods com limit de 2 vCPU passariam de 15 logins/s. Na prática, o limite viria antes da capacidade livre dos nós (~1 vCPU cada) ou do `db-f1-micro`. Um teste de estresse, com rampa até a falha, confirmaria onde.
- **Alertas sob carga real:** o alerta de força bruta disparou com tráfego misturado (90% legítimo), e os alertas de latência, 5xx, heap e pool não dispararam. Isso indica que os limites não geram falso positivo nessa carga.
