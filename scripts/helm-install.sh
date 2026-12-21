#!/usr/bin/env bash
# Instala ou atualiza os charts Helm do projeto, na ordem certa.
#
# Idempotente: usa `helm upgrade --install`, então serve para a primeira
# instalação e para aplicar mudanças nos values.yaml depois.
#
# Uso:
#   scripts/helm-install.sh                 # tudo, pedindo confirmação
#   scripts/helm-install.sh loki alloy      # só os componentes escolhidos
#   scripts/helm-install.sh --dry-run       # valida no servidor, não muda nada
#   scripts/helm-install.sh --yes           # sem confirmação (automação)
#
# Componentes, na ordem de instalação:
#   eso         External Secrets Operator + ClusterSecretStore
#   prometheus  kube-prometheus-stack (Prometheus, Alertmanager, Grafana)
#   loki        Loki (logs)
#   alloy       Alloy (coletor de logs)
#
# Pré-requisitos: kubectl apontando para o cluster (gcloud container clusters
# get-credentials ...), helm 3.13+ ou 4, e o Terraform já aplicado (o Secret
# Manager precisa ter os segredos que o ESO vai ler).
#
# Não instala o que não é Helm (Keycloak, cloudflared, dashboards, alertas,
# ServiceMonitor): ver docs/k8s.md e docs/observability.md.

set -euo pipefail

# Versões fixadas: a instalação é reprodutível e uma atualização de chart é
# uma mudança revisável neste arquivo.
ESO_VERSION="3.0.0"
KPS_VERSION="96.9.1"
LOKI_VERSION="22.6.0"
ALLOY_VERSION="1.17.0"

# Parte do nome do contexto do kubectl que identifica o cluster certo.
EXPECTED_CONTEXT="${EXPECTED_CONTEXT:-keycloak-gke}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ALL_COMPONENTS=(eso prometheus loki alloy)

DRY_RUN=false
ASSUME_YES=false
COMPONENTS=()

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[aviso] %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31m[erro] %s\033[0m\n' "$*" >&2; exit 1; }

usage() { sed -n '2,25p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=true ;;
    --yes|-y)  ASSUME_YES=true ;;
    -h|--help) usage; exit 0 ;;
    eso|prometheus|loki|alloy) COMPONENTS+=("$arg") ;;
    *) die "argumento desconhecido: $arg (use --help)" ;;
  esac
done
[[ ${#COMPONENTS[@]} -eq 0 ]] && COMPONENTS=("${ALL_COMPONENTS[@]}")

wants() {
  local c
  for c in "${COMPONENTS[@]}"; do [[ "$c" == "$1" ]] && return 0; done
  return 1
}

# Opções repetidas em todo helm/kubectl conforme o modo.
# No dry-run o helm imprime todos os manifests renderizados; o helm_up
# descarta essa saída e mostra só o resultado da validação.
HELM_MODE=(--wait --timeout 10m)
KUBECTL_MODE=()
if $DRY_RUN; then
  HELM_MODE=(--dry-run=server)
  KUBECTL_MODE=(--dry-run=server)
fi

helm_up() {
  if $DRY_RUN; then
    helm upgrade --install "$@" "${HELM_MODE[@]}" >/dev/null && echo "dry-run ok"
  else
    helm upgrade --install "$@" "${HELM_MODE[@]}"
  fi
}

# ---------------------------------------------------------------------------
# Verificações antes de mexer no cluster
# ---------------------------------------------------------------------------
command -v helm    >/dev/null || die "helm não encontrado no PATH"
command -v kubectl >/dev/null || die "kubectl não encontrado no PATH"

CONTEXT="$(kubectl config current-context 2>/dev/null)" || die "kubectl sem contexto configurado"
[[ "$CONTEXT" == *"$EXPECTED_CONTEXT"* ]] \
  || die "contexto atual '$CONTEXT' não parece ser o cluster do projeto ('$EXPECTED_CONTEXT'). Ajuste com 'kubectl config use-context' ou EXPECTED_CONTEXT=..."

echo "Contexto:    $CONTEXT"
echo "Componentes: ${COMPONENTS[*]}"
echo "Modo:        $($DRY_RUN && echo 'dry-run (nada é alterado)' || echo 'aplicar')"

if ! $DRY_RUN && ! $ASSUME_YES; then
  read -r -p "Continuar? [s/N] " answer
  [[ "$answer" =~ ^[sSyY]$ ]] || { echo "Cancelado."; exit 1; }
fi

# ---------------------------------------------------------------------------
# Repositórios e namespaces
# ---------------------------------------------------------------------------
log "Repositórios Helm"
wants eso        && helm repo add external-secrets     https://charts.external-secrets.io                  --force-update >/dev/null
wants prometheus && helm repo add prometheus-community https://prometheus-community.github.io/helm-charts  --force-update >/dev/null
wants loki       && helm repo add grafana-community    https://grafana-community.github.io/helm-charts     --force-update >/dev/null
wants alloy      && helm repo add grafana              https://grafana.github.io/helm-charts               --force-update >/dev/null
helm repo update >/dev/null
echo "ok"

# Namespaces com os rótulos de Pod Security Standards. Precisam existir antes
# dos charts, senão o Helm criaria namespaces sem os rótulos.
log "Namespaces (k8s/namespaces.yaml)"
kubectl apply "${KUBECTL_MODE[@]}" -f "$ROOT/k8s/namespaces.yaml"

# ---------------------------------------------------------------------------
# External Secrets Operator
# ---------------------------------------------------------------------------
if wants eso; then
  log "External Secrets Operator $ESO_VERSION"
  helm_up external-secrets external-secrets/external-secrets \
    --namespace external-secrets \
    --version "$ESO_VERSION" \
    --set installCRDs=true

  # O ClusterSecretStore usa os CRDs que o chart acabou de instalar.
  log "ClusterSecretStore gcp-secret-manager"
  if $DRY_RUN && ! kubectl get crd clustersecretstores.external-secrets.io >/dev/null 2>&1; then
    warn "CRDs do ESO ainda não existem; o dry-run do ClusterSecretStore é pulado"
  else
    kubectl apply "${KUBECTL_MODE[@]}" -f "$ROOT/k8s/external-secrets/cluster-secret-store.yaml"
    $DRY_RUN || kubectl wait --for=condition=Ready clustersecretstore/gcp-secret-manager --timeout=2m
  fi
fi

# ---------------------------------------------------------------------------
# kube-prometheus-stack
# ---------------------------------------------------------------------------
if wants prometheus; then
  # O Grafana lê a senha de admin do Secret grafana-admin (existingSecret).
  # Sem ele o pod do Grafana não sobe, então o ExternalSecret vem antes.
  log "Senha do Grafana (ExternalSecret grafana-admin)"
  kubectl apply "${KUBECTL_MODE[@]}" -f "$ROOT/k8s/monitoring/grafana-admin-external-secret.yaml"
  $DRY_RUN || kubectl wait --for=condition=Ready externalsecret/grafana-admin -n monitoring --timeout=2m

  log "kube-prometheus-stack $KPS_VERSION"
  helm_up kube-prometheus-stack prometheus-community/kube-prometheus-stack \
    --namespace monitoring \
    --version "$KPS_VERSION" \
    -f "$ROOT/observability/prometheus/values.yaml"
fi

# ---------------------------------------------------------------------------
# Loki e Alloy
# ---------------------------------------------------------------------------
if wants loki; then
  log "Loki $LOKI_VERSION"
  helm_up loki grafana-community/loki \
    --namespace monitoring \
    --version "$LOKI_VERSION" \
    -f "$ROOT/observability/loki/values.yaml"
fi

if wants alloy; then
  log "Alloy $ALLOY_VERSION"
  helm_up alloy grafana/alloy \
    --namespace monitoring \
    --version "$ALLOY_VERSION" \
    -f "$ROOT/observability/alloy/values.yaml"
fi

# ---------------------------------------------------------------------------
log "Releases"
helm list -A
