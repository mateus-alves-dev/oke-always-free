#!/usr/bin/env bash
# Torna o endpoint PRIVADO do cluster o padrão do kubectl, usando o túnel
# Cloudflare + WARP. O kubeconfig-privado gerado pelo Terraform usa os mesmos
# nomes de cluster/contexto do público, então este script registra uma cópia
# própria em ~/.kube/config sob nomes fixos (`oke-free-private`), preserva os
# demais contextos e deixa esse contexto como atual.
#
# Rode de novo depois de recriar o cluster ou trocar o endpoint privado: os
# dados de servidor, CA e token são relidos de kubeconfig-private.
#
# O endpoint público continua existindo como fallback e segue restrito a
# api_allowed_cidrs; para usá-lo, troque de contexto com
# `kubectl config use-context <contexto-público>`.
set -euo pipefail

cd "$(dirname "$0")/.."

privado="kubeconfig-private"
cluster="oke-free-private"
usuario="oke-free-private"
contexto="oke-free-private"
alvo="${KUBECONFIG:-$HOME/.kube/config}"

if [ ! -f "$privado" ]; then
  echo "ERRO: $privado não existe. Rode 'terraform apply' para gerá-lo." >&2
  exit 1
fi

for bin in kubectl python3; do
  command -v "$bin" >/dev/null || { echo "ERRO: $bin não encontrado no PATH." >&2; exit 1; }
done

dados=$(kubectl config view --raw --kubeconfig="$privado" --minify -o json)

campo() {
  DADOS="$dados" python3 -c '
import json, os, sys
doc = json.loads(os.environ["DADOS"])
alvo = doc
for chave in sys.argv[1:]:
    alvo = alvo[int(chave)] if chave.isdigit() else alvo[chave]
sys.stdout.write(alvo)
' "$@"
}

servidor=$(campo clusters 0 cluster server)
ca=$(campo clusters 0 cluster certificate-authority-data)
exec_cmd=$(campo users 0 user exec command)
exec_api=$(campo users 0 user exec apiVersion)
exec_modo=$(DADOS="$dados" python3 -c '
import json, os, sys
doc = json.loads(os.environ["DADOS"])
sys.stdout.write(doc["users"][0]["user"]["exec"].get("interactiveMode", "IfAvailable"))
')

exec_flags=()
while IFS= read -r argumento; do
  exec_flags+=(--exec-arg="$argumento")
done < <(DADOS="$dados" python3 -c '
import json, os
doc = json.loads(os.environ["DADOS"])
for argumento in doc["users"][0]["user"]["exec"].get("args", []):
    print(argumento)
')

exec_envs=(--exec-env="SUPPRESS_LABEL_WARNING=True")
while IFS= read -r env_par; do
  exec_envs+=(--exec-env="$env_par")
done < <(DADOS="$dados" python3 -c '
import json, os
doc = json.loads(os.environ["DADOS"])
for item in doc["users"][0]["user"]["exec"].get("env") or []:
    nome = item.get("name", "")
    if nome and nome != "SUPPRESS_LABEL_WARNING":
        valor = item.get("value", "")
        print(f"{nome}={valor}")
')

ca_file=$(mktemp -t oke-ca)
trap 'rm -f "$ca_file"' EXIT
printf '%s' "$ca" | python3 -c 'import base64, sys; sys.stdout.buffer.write(base64.b64decode(sys.stdin.read()))' > "$ca_file"

mkdir -p "$(dirname "$alvo")"
if [ -f "$alvo" ]; then
  # Mantém o backup fora de ~/.kube para evitar que o Freelens/Lens importe
  # arquivos .bak como clusters duplicados.
  backup_dir="${KUBECONFIG_BACKUP_DIR:-$HOME/.kube-backups}"
  mkdir -p "$backup_dir"
  chmod 700 "$backup_dir"
  backup="$backup_dir/$(basename "$alvo").bak.$(date +%Y%m%d-%H%M%S)"
  cp "$alvo" "$backup"
  chmod 600 "$backup"
  echo "Backup do kubeconfig: $backup"
fi

kubectl config set-cluster "$cluster" \
  --server="$servidor" \
  --certificate-authority="$ca_file" \
  --embed-certs=true >/dev/null

kubectl config set-credentials "$usuario" \
  --exec-command="$exec_cmd" \
  --exec-api-version="$exec_api" \
  --exec-interactive-mode="$exec_modo" \
  ${exec_flags[@]+"${exec_flags[@]}"} \
  ${exec_envs[@]+"${exec_envs[@]}"} >/dev/null

kubectl config set-context "$contexto" \
  --cluster="$cluster" \
  --user="$usuario" >/dev/null

kubectl config use-context "$contexto" >/dev/null

echo "Contexto atual: $contexto -> $servidor (via WARP)"
echo
kubectl config get-contexts
