#!/usr/bin/env bash
# Cria/atualiza os Secrets grafana-cloud-credentials e mysql-monitoring-credentials
# no namespace `monitoring` sem ecoar tokens/senhas e sem gravar arquivos temporários.
set +x
set -euo pipefail

command -v kubectl >/dev/null || { echo "kubectl não encontrado." >&2; exit 1; }
kubectl --request-timeout=15s get namespace monitoring >/dev/null || {
  echo "Namespace 'monitoring' não encontrado. Execute: kubectl apply -f k8s/monitoring/namespace.yaml" >&2
  exit 1
}

trap 'unset PROM_URL PROM_USER LOKI_URL LOKI_USER OTLP_URL OTLP_USER GRAFANA_API_TOKEN MYSQL_MON_USER MYSQL_MON_PASS update_mysql' EXIT

prompt_value() {
  local var_name="$1"
  local prompt_text="$2"
  local default_value="${3:-}"
  local current="${!var_name:-}"
  if [[ -n "$current" ]]; then
    return 0
  fi
  if [[ -n "$default_value" ]]; then
    read -r -p "$prompt_text [$default_value]: " current </dev/tty
    current="${current:-$default_value}"
  else
    read -r -p "$prompt_text: " current </dev/tty
  fi
  if [[ -z "$current" ]]; then
    echo "Valor obrigatório não informado para: $var_name" >&2
    exit 1
  fi
  printf -v "$var_name" '%s' "$current"
}

prompt_secret() {
  local var_name="$1"
  local prompt_text="$2"
  local current="${!var_name:-}"
  if [[ -n "$current" ]]; then
    return 0
  fi
  IFS= read -r -s -p "$prompt_text (entrada oculta): " current </dev/tty
  printf '\n' >&2
  if [[ -z "$current" ]]; then
    echo "Valor obrigatório não informado para: $var_name" >&2
    exit 1
  fi
  printf -v "$var_name" '%s' "$current"
}

echo "==> Configurando Secret 'grafana-cloud-credentials' em monitoring"
prompt_value PROM_URL "Prometheus remote_write URL (ex: https://prometheus-prod-XX.grafana.net/api/prom/push)"
prompt_value PROM_USER "Prometheus Instance ID / Username"
prompt_value LOKI_URL "Loki push URL (ex: https://logs-prod-XX.grafana.net/loki/api/v1/push)"
prompt_value LOKI_USER "Loki Instance ID / Username"
prompt_value OTLP_URL "OTLP Gateway URL (ex: https://otlp-gateway-prod-XX.grafana.net/otlp)"
prompt_value OTLP_USER "OTLP Instance ID / Username"
prompt_secret GRAFANA_API_TOKEN "Grafana Cloud Access Policy Token (metrics/logs/traces write)"

kubectl -n monitoring create secret generic grafana-cloud-credentials \
  --from-literal=prometheus_url="$PROM_URL" \
  --from-literal=prometheus_username="$PROM_USER" \
  --from-literal=loki_url="$LOKI_URL" \
  --from-literal=loki_username="$LOKI_USER" \
  --from-literal=otlp_url="$OTLP_URL" \
  --from-literal=otlp_username="$OTLP_USER" \
  --from-literal=api_token="$GRAFANA_API_TOKEN" \
  --dry-run=client -o yaml |
  kubectl --request-timeout=30s apply --server-side \
    --field-manager=grafana-cloud-secrets -f -

unset PROM_URL PROM_USER LOKI_URL LOKI_USER OTLP_URL OTLP_USER GRAFANA_API_TOKEN
echo "Secret 'grafana-cloud-credentials' aplicado."

update_mysql="s"
if [[ -z "${MYSQL_MON_PASS:-}" ]]; then
  read -r -p "Configurar/atualizar Secret 'mysql-monitoring-credentials'? [s/N]: " update_mysql </dev/tty
fi

if [[ "$update_mysql" =~ ^[sSyY]$ || -n "${MYSQL_MON_PASS:-}" ]]; then
  prompt_value MYSQL_MON_USER "Usuário MySQL de monitoramento" "grafana_exporter"
  prompt_secret MYSQL_MON_PASS "Senha do usuário '$MYSQL_MON_USER'"

  kubectl -n monitoring create secret generic mysql-monitoring-credentials \
    --from-literal=username="$MYSQL_MON_USER" \
    --from-literal=password="$MYSQL_MON_PASS" \
    --dry-run=client -o yaml |
    kubectl --request-timeout=30s apply --server-side \
      --field-manager=grafana-cloud-secrets -f -

  unset MYSQL_MON_USER MYSQL_MON_PASS
  echo "Secret 'mysql-monitoring-credentials' aplicado."
else
  echo "Etapa do MySQL pulada (mantenha ou crie 'mysql-monitoring-credentials' antes de rodar install-monitoring.sh)."
fi
