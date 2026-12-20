#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MON_DIR="$ROOT_DIR/k8s/monitoring"
K8S_MON_CHART_VERSION="4.6.4"
TRAEFIK_CHART_VERSION="41.6.1"

command -v helm >/dev/null || { echo "helm não encontrado." >&2; exit 1; }
command -v kubectl >/dev/null || { echo "kubectl não encontrado." >&2; exit 1; }

echo "==> Aplicando namespace e RBAC mínimo de Secrets em monitoring"
kubectl apply -f "$MON_DIR/namespace.yaml"
kubectl apply -f "$MON_DIR/rbac-secrets.yaml"

for secret_name in grafana-cloud-credentials mysql-monitoring-credentials; do
  if ! kubectl -n monitoring get secret "$secret_name" >/dev/null 2>&1; then
    cat >&2 <<EOF
ERRO: Secret '$secret_name' não encontrado no namespace 'monitoring'.
Execute primeiro:
  ./scripts/set-grafana-cloud-secrets.sh
(Veja k8s/monitoring/README.md para obter os endpoints, tokens e criar o usuário MySQL.)
EOF
    exit 1
  fi
done

if [[ -z "${MYSQL_HOST:-}" ]]; then
  command -v terraform >/dev/null || {
    echo "ERRO: defina MYSQL_HOST=<ip-privado-mysql> ou instale o terraform para ler 'mysql_ip'." >&2
    exit 1
  }
  MYSQL_HOST="$(terraform -chdir="$ROOT_DIR" output -raw mysql_ip)"
fi

if [[ -z "$MYSQL_HOST" ]]; then
  echo "ERRO: MYSQL_HOST vazio." >&2
  exit 1
fi

echo "==> Atualizando repositórios Helm (grafana, traefik)"
helm repo add grafana https://grafana.github.io/helm-charts >/dev/null 2>&1 || true
helm repo add traefik https://traefik.github.io/charts >/dev/null 2>&1 || true
helm repo update grafana traefik

echo "==> Instalando/atualizando grafana/k8s-monitoring ($K8S_MON_CHART_VERSION) em monitoring"
helm upgrade --install k8s-monitoring grafana/k8s-monitoring \
  --version "$K8S_MON_CHART_VERSION" \
  --namespace monitoring \
  -f "$MON_DIR/k8s-monitoring-values.yaml" \
  --set "integrations.mysql.instances[0].exporter.dataSource.host=$MYSQL_HOST" \
  --wait --timeout 5m

echo "==> Atualizando traefik/traefik ($TRAEFIK_CHART_VERSION) em traefik"
helm upgrade --install traefik traefik/traefik \
  --version "$TRAEFIK_CHART_VERSION" \
  --namespace traefik \
  -f "$ROOT_DIR/k8s/traefik-values.yaml" \
  --wait --timeout 5m

echo "==> Conferindo que o único LoadBalancer continua Always Free (flexível, 10 Mbps)"
"$ROOT_DIR/scripts/check-load-balancers.sh"

echo "==> Status dos recursos em monitoring"
kubectl -n monitoring get pods,svc -o wide
