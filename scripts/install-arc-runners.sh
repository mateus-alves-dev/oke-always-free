#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARC_DIR="$ROOT_DIR/k8s/actions-runners"
ARC_CHART_VERSION="0.15.1"
CONTROLLER_CHART="oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set-controller"
SCALE_SET_CHART="oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set"

echo "==> Garantindo controller ARC ($ARC_CHART_VERSION) em arc-systems"
helm upgrade --install arc-controller "$CONTROLLER_CHART" \
  --version "$ARC_CHART_VERSION" \
  --namespace arc-systems --create-namespace \
  -f "$ARC_DIR/controller-values.yaml" \
  --wait --timeout 5m

echo "==> Aplicando namespace e RBAC mínimo dos deployers"
kubectl apply -f "$ARC_DIR/namespace.yaml"
kubectl apply -f "$ARC_DIR/rbac-autovitrine.yaml"
kubectl apply -f "$ARC_DIR/rbac-pontto.yaml"
kubectl apply -f "$ARC_DIR/rbac-prompt-expert.yaml"

echo "==> Verificando Secret oke-arc-github em arc-runners"
if ! kubectl -n arc-runners get secret oke-arc-github >/dev/null 2>&1; then
  cat >&2 <<'EOF'
ERRO: Secret 'oke-arc-github' não encontrado no namespace 'arc-runners'.
Crie o Secret do GitHub App antes de instalar os scale sets (veja k8s/actions-runners/README.md):

  kubectl -n arc-runners create secret generic oke-arc-github \
    --from-literal=github_app_id="<APP_ID>" \
    --from-literal=github_app_installation_id="<INSTALLATION_ID>" \
    --from-file=github_app_private_key="/caminho/seguro/chave.pem"
EOF
  exit 1
fi

install_scale_set() {
  local release_name="$1"
  local values_file="$2"
  echo "==> Instalando/atualizando scale set: $release_name"
  helm upgrade --install "$release_name" "$SCALE_SET_CHART" \
    --version "$ARC_CHART_VERSION" \
    --namespace arc-runners \
    -f "$ARC_DIR/runner-scale-set-shared-values.yaml" \
    -f "$ARC_DIR/$values_file" \
    --wait --timeout 5m
}

install_scale_set autovitrine-deploy scale-set-autovitrine.yaml
install_scale_set pontto-deploy scale-set-pontto.yaml
install_scale_set prompt-expert-deploy scale-set-prompt-expert.yaml

echo "==> Status atual dos listeners e scale sets"
kubectl get pods -n arc-systems
kubectl get autoscalingrunnersets -n arc-runners
