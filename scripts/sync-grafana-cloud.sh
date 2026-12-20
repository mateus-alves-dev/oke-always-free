#!/usr/bin/env bash
# Provisiona de forma idempotente no Grafana Cloud Free:
# - Pasta "OKE Always Free" (uid: oke-always-free)
# - Contact Point de e-mail ("oke-alert-email") + Notification Policy padrão
# - Regras de alerta em k8s/monitoring/grafana/alert-rules.json
# - Dashboards em k8s/monitoring/grafana/ (Cluster, Traefik, MySQL HeatWave e aplicações)
set +x
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GRAFANA_DIR="$ROOT_DIR/k8s/monitoring/grafana"
FOLDER_UID="oke-always-free"
FOLDER_TITLE="OKE Always Free"
CONTACT_POINT_UID="oke-alert-email"
CONTACT_POINT_NAME="oke-alert-email"
DISABLE_PROVENANCE="${DISABLE_PROVENANCE:-true}"
DASHBOARDS_ONLY=false
if [[ "${1:-}" == "--dashboards-only" ]]; then
  DASHBOARDS_ONLY=true
fi

command -v curl >/dev/null || { echo "curl não encontrado." >&2; exit 1; }
command -v jq >/dev/null || { echo "jq não encontrado." >&2; exit 1; }

trap 'unset GRAFANA_SA_TOKEN' EXIT

if [[ -z "${GRAFANA_URL:-}" ]]; then
  read -r -p "URL do stack Grafana Cloud (ex: https://meu-stack.grafana.net): " GRAFANA_URL </dev/tty
fi
GRAFANA_URL="${GRAFANA_URL%/}"

if [[ -z "${GRAFANA_SA_TOKEN:-}" ]]; then
  IFS= read -r -s -p "Service Account Token do Grafana Cloud (entrada oculta): " GRAFANA_SA_TOKEN </dev/tty
  printf '\n' >&2
fi

if [[ "$DASHBOARDS_ONLY" == "false" && -z "${ALERT_EMAIL:-}" ]]; then
  read -r -p "E-mail destinatário dos alertas: " ALERT_EMAIL </dev/tty
fi

if [[ "$DASHBOARDS_ONLY" == "false" ]]; then
  [[ -n "$GRAFANA_URL" && -n "$GRAFANA_SA_TOKEN" && -n "$ALERT_EMAIL" ]] || {
    echo "GRAFANA_URL, GRAFANA_SA_TOKEN e ALERT_EMAIL são obrigatórios." >&2
    exit 1
  }
else
  [[ -n "$GRAFANA_URL" && -n "$GRAFANA_SA_TOKEN" ]] || {
    echo "GRAFANA_URL e GRAFANA_SA_TOKEN são obrigatórios." >&2
    exit 1
  }
fi

api() {
  local method="$1"
  local path="$2"
  local body="${3:-}"
  local extra_headers=()
  if [[ "$DISABLE_PROVENANCE" == "true" ]]; then
    extra_headers+=(-H "X-Disable-Provenance: true")
  fi
  if [[ -n "$body" ]]; then
    curl -fsS -X "$method" "${GRAFANA_URL}${path}" \
      -H "Authorization: Bearer ${GRAFANA_SA_TOKEN}" \
      -H "Content-Type: application/json" \
      "${extra_headers[@]}" \
      -d "$body"
  else
    curl -fsS -X "$method" "${GRAFANA_URL}${path}" \
      -H "Authorization: Bearer ${GRAFANA_SA_TOKEN}" \
      -H "Content-Type: application/json" \
      "${extra_headers[@]}"
  fi
}

echo "==> Descobrindo datasources Prometheus, Loki e Tempo"
datasources_json="$(api GET /api/datasources)"

PROM_UID="${PROM_UID:-$(jq -r '[.[] | select(.type=="prometheus") | select(.name | test("grafanacloud-.*-prom"))][0].uid // [.[] | select(.type=="prometheus")][0].uid // empty' <<<"$datasources_json")}"
LOKI_UID="${LOKI_UID:-$(jq -r '[.[] | select(.type=="loki") | select(.name | test("grafanacloud-.*-logs"))][0].uid // [.[] | select(.type=="loki")][0].uid // empty' <<<"$datasources_json")}"
TEMPO_UID="${TEMPO_UID:-$(jq -r '[.[] | select(.type=="tempo") | select(.uid=="grafanacloud-traces" or (.name | test("grafanacloud-.*-traces")))][0].uid // [.[] | select(.type=="tempo")][0].uid // empty' <<<"$datasources_json")}"

if [[ -z "$PROM_UID" || -z "$LOKI_UID" || -z "$TEMPO_UID" ]]; then
  echo "ERRO: não foi possível localizar datasources Prometheus ($PROM_UID), Loki ($LOKI_UID) e/ou Tempo ($TEMPO_UID)." >&2
  exit 1
fi
echo "    Prometheus UID: $PROM_UID"
echo "    Loki UID:       $LOKI_UID"
echo "    Tempo UID:      $TEMPO_UID"

echo "==> Garantindo pasta '$FOLDER_TITLE' ($FOLDER_UID)"
if ! api GET "/api/folders/${FOLDER_UID}" >/dev/null 2>&1; then
  api POST /api/folders "$(jq -nc --arg uid "$FOLDER_UID" --arg title "$FOLDER_TITLE" '{uid: $uid, title: $title}')" >/dev/null
fi
sleep 1

if [[ "$DASHBOARDS_ONLY" == "false" ]]; then
  echo "==> Configurando Contact Point de e-mail ($CONTACT_POINT_NAME -> $ALERT_EMAIL)"
  cp_payload="$(jq -nc \
    --arg uid "$CONTACT_POINT_UID" \
    --arg name "$CONTACT_POINT_NAME" \
    --arg email "$ALERT_EMAIL" \
    '{
      uid: $uid,
      name: $name,
      type: "email",
      disableResolveMessage: false,
      settings: {
        addresses: $email,
        singleEmail: true
      }
    }')"
  if api GET "/api/v1/provisioning/contact-points" | jq -e --arg uid "$CONTACT_POINT_UID" '.[] | select(.uid == $uid)' >/dev/null; then
    api PUT "/api/v1/provisioning/contact-points/${CONTACT_POINT_UID}" "$cp_payload" >/dev/null
  else
    api POST "/api/v1/provisioning/contact-points" "$cp_payload" >/dev/null
  fi
  sleep 1

  echo "==> Configurando Notification Policy padrão"
  policy_payload="$(jq -nc \
    --arg receiver "$CONTACT_POINT_NAME" \
    '{
      receiver: $receiver,
      group_by: ["alertname", "namespace"],
      group_wait: "30s",
      group_interval: "5m",
      repeat_interval: "4h"
    }')"
  api PUT /api/v1/provisioning/policies "$policy_payload" >/dev/null
  sleep 1

  echo "==> Sincronizando grupos de alerta em alert-rules.json"
  group_count="$(jq '.groups | length' "$GRAFANA_DIR/alert-rules.json")"
  for ((i = 0; i < group_count; i++)); do
    group_name="$(jq -r ".groups[$i].name" "$GRAFANA_DIR/alert-rules.json")"
    group_payload="$(jq -c \
      --arg folder "$FOLDER_UID" \
      --arg prom "$PROM_UID" \
      --arg loki "$LOKI_UID" \
      --arg tempo "$TEMPO_UID" \
      "
      .groups[$i]
      | {
          title: .name,
          folderUid: \$folder,
          interval: (if .interval == \"1m\" then 60 else 60 end),
          rules: .rules
        }
      | walk(
          if type == \"string\" then
            gsub(\"__PROM_UID__\"; \$prom) | gsub(\"__LOKI_UID__\"; \$loki) | gsub(\"__TEMPO_UID__\"; \$tempo)
          else .
          end
        )
      " "$GRAFANA_DIR/alert-rules.json")"
    echo "    PUT rule-group: $group_name"
    api PUT "/api/v1/provisioning/folder/${FOLDER_UID}/rule-groups/${group_name}" "$group_payload" >/dev/null
    sleep 1
  done
fi

echo "==> Importando dashboards"
for path in "$GRAFANA_DIR"/dashboard-*.json; do
  file="$(basename "$path")"
  dash_payload="$(jq -c \
    --arg folder "$FOLDER_UID" \
    --arg prom "$PROM_UID" \
    --arg loki "$LOKI_UID" \
    --arg tempo "$TEMPO_UID" \
    '
    walk(
      if type == "string" then
        gsub("__PROM_UID__"; $prom) | gsub("__LOKI_UID__"; $loki) | gsub("__TEMPO_UID__"; $tempo)
      else .
      end
    )
    | { dashboard: ., folderUid: $folder, overwrite: true }
    ' "$path")"
  echo "    POST dashboard: $file"
  api POST /api/dashboards/db "$dash_payload" >/dev/null
  sleep 1
done

if [[ "$DASHBOARDS_ONLY" == "false" ]]; then
  echo "==> Sincronização concluída. Envie um teste manual no Contact Point '$CONTACT_POINT_NAME' pela UI do Grafana Cloud para validar a caixa de entrada."
else
  echo "==> Sincronização de dashboards concluída."
fi
