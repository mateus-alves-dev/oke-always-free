# Observabilidade com Grafana Cloud Free

Esta configuração coleta telemetria do cluster **OKE Always Free**, do **Traefik**, das **aplicações** (logs + receptor OpenTelemetry) e do **MySQL HeatWave (`MySQL.Free`)**, enviando tudo para o **Grafana Cloud Free** (10.000 séries ativas, 50 GB/mês de logs, 50 GB/mês de traces, retenção de 14 dias, sem cobrança automática).

## Arquitetura enxuta

- **2 coletores Grafana Alloy** (`grafana/k8s-monitoring` `4.6.4`), sem TSDB/Grafana locais e sem `node-exporter` separado:
  - `alloy-agent` (DaemonSet): métricas dos nós Linux (`prometheus.exporter.unix`) + coleta de logs de pods (`podLogsViaLoki`).
  - `alloy-cluster` (Deployment singleton): métricas do cluster (`kubelet`, `cAdvisor`, `kube-state-metrics`), eventos Kubernetes, métricas do Traefik (`annotationAutodiscovery`), integração MySQL (`prometheus.exporter.mysql`) e receptor **OTLP** (`:4317` gRPC e `:4318` HTTP) com `spanMetrics`.
- **Zero** `Service type: LoadBalancer` extra e **zero** `PVC` novo. O único Load Balancer permanece o do Traefik (flexível, 10 Mbps).
- **Zero** alteração no Terraform da OCI: o egresso HTTPS via NAT e a regra NSG `3306` para o MySQL já existem para os workers.

## 1. Coletar credenciais no Grafana Cloud Free

No painel da sua stack em [Grafana Cloud](https://grafana.com/):

1. Em **Connections → OpenTelemetry / Prometheus / Loki → Details**, anote:
   - URL e Instance ID/Username do **Prometheus** (`.../api/prom/push`).
   - URL e Instance ID/Username do **Loki** (`.../loki/api/v1/push`).
   - URL e Instance ID/Username do **OTLP Gateway** (`.../otlp`).
2. Em **Security → Cloud Access Policies**, crie um token com escopos `metrics:write`, `logs:write` e `traces:write`.
3. Em **Administration → Users and access → Service accounts**, crie uma Service Account (role `Admin` ou `Editor` com permissão de Alerting e Dashboards) e gere um **Service Account Token** (usado apenas pelo `sync-grafana-cloud.sh`).

## 2. Criar o usuário de monitoramento no MySQL HeatWave

Com o **WARP conectado** (veja [guia do Cloudflare Tunnel](../cloudflare/README.md)), execute o SQL de [mysql-monitoring-user.sql](mysql-monitoring-user.sql) usando uma senha aleatória forte (sem gravá-la no Git):

```bash
mysql --protocol=TCP --host="$(terraform output -raw mysql_ip)" --port=3306 \
  --user="$(terraform output -raw mysql_admin_username)" --ssl-mode=REQUIRED -p
```

Cole o conteúdo de `k8s/monitoring/mysql-monitoring-user.sql` substituindo `SUBSTITUA_POR_SENHA_FORTE` pela senha gerada. Valide `SHOW GRANTS FOR 'grafana_exporter'@'%';` e as variáveis de `performance_schema` / `slow_query_log`.

## 3. Gravar os Secrets no cluster

```bash
kubectl apply -f k8s/monitoring/namespace.yaml
kubectl apply -f k8s/monitoring/rbac-secrets.yaml
./scripts/set-grafana-cloud-secrets.sh
```

O script solicita URLs, usernames, o Cloud Access Policy Token e a senha do usuário `grafana_exporter` com entrada oculta (`read -r -s`) e aplica os Secrets via `--server-side` sem criar arquivos temporários.

## 4. Instalar o Alloy e atualizar o Traefik

```bash
./scripts/install-monitoring.sh
```

O script:
- Valida a existência dos Secrets `grafana-cloud-credentials` e `mysql-monitoring-credentials`.
- Obtém o IP privado do MySQL via `terraform output -raw mysql_ip` (ou use `MYSQL_HOST=<ip> ./scripts/install-monitoring.sh`).
- Instala/atualiza `grafana/k8s-monitoring` `4.6.4` no namespace `monitoring`.
- Atualiza `traefik/traefik` `41.6.1` com métricas por router (`addRoutersLabels: true`), access logs em JSON (sem headers nem query params sensíveis) e tracing OTLP (`sampleRate: 0.2`), preservando as 4 anotações do Load Balancer Always Free.
- Executa `./scripts/check-load-balancers.sh` para confirmar que continua existindo apenas 1 LB flexível de 10 Mbps.

## 5. Sincronizar dashboards e alertas no Grafana Cloud

```bash
./scripts/sync-grafana-cloud.sh
```

O script descobre automaticamente os UIDs dos datasources Prometheus, Loki e Tempo da stack, cria a pasta **OKE Always Free**, configura o Contact Point de e-mail (`oke-alert-email`), ajusta a Notification Policy padrão, aplica os 3 grupos de regras (`oke-availability`, `oke-resources`, `oke-errors`) e importa todos os 8 dashboards de `k8s/monitoring/grafana/dashboard-*.json` (use `--dashboards-only` para atualizar só os dashboards):

- Infraestrutura: **Cluster Kubernetes** (`oke-cluster-overview`), **Traefik** (`oke-traefik-overview`) e **MySQL HeatWave** (`oke-mysql-heatwave`).
- Aplicações: **AutoVitrine** (`oke-app-autovitrine`), **Invest AI** (`oke-app-invest-ai`), **Pontto** (`oke-app-pontto`), **Prompt Expert** (`oke-app-prompt-expert`) e **Zap Agent** (`oke-app-zap-agent`).

Após rodar o script, abra **Alerting → Contact points → oke-alert-email → Edit → Test** na UI do Grafana Cloud para confirmar a entrega na sua caixa de entrada.

## 6. Instrumentação OpenTelemetry nas aplicações

O cluster já expõe o receptor OTLP interno (apenas `ClusterIP`, sem exposição pública):

- **HTTP (recomendado)**: `http://k8s-monitoring-alloy-cluster.monitoring.svc.cluster.local:4318`
- **gRPC**: `http://k8s-monitoring-alloy-cluster.monitoring.svc.cluster.local:4317`

Para `autocommerce`, `invest-ai`, `pontto`, `prompt-expert` e `zap-agent` (gerenciadas fora deste repositório), adicione o SDK OpenTelemetry da linguagem e defina estas variáveis no Deployment:

```yaml
env:
  - name: OTEL_SERVICE_NAME
    value: "nome-da-aplicacao"
  - name: OTEL_EXPORTER_OTLP_ENDPOINT
    value: "http://k8s-monitoring-alloy-cluster.monitoring.svc.cluster.local:4318"
  - name: OTEL_EXPORTER_OTLP_PROTOCOL
    value: "http/protobuf"
  - name: OTEL_TRACES_EXPORTER
    value: "otlp"
  - name: OTEL_METRICS_EXPORTER
    value: "otlp"
  - name: OTEL_LOGS_EXPORTER
    value: "none" # logs já são coletados de stdout/stderr pelo alloy-agent
  - name: OTEL_PROPAGATORS
    value: "tracecontext,baggage"
  - name: OTEL_RESOURCE_ATTRIBUTES
    value: "deployment.environment=production,k8s.cluster.name=oke-free"
```

Dicas práticas:
- O Traefik já inicia o trace na borda (`sampleRate: 0.2`) e propaga o header W3C `traceparent`; ao usar `tracecontext`, os spans internos da app aparecem ligados ao trace da requisição HTTP no Tempo.
- Inclua `trace_id` e `span_id` nos logs JSON da aplicação para correlacionar **Logs ↔ Traces** diretamente no Grafana Explore.
- O `podLogsViaLoki` já coleta `stdout`/`stderr` de todas as aplicações (exceto `kube-system` e `monitoring`) e descarta ruído de healthchecks (`/health`, `/healthz`, `/ready`, `/ping`, `kube-probe`).
- O `applicationObservability` também descarta spans e spanmetrics de healthcheck/readiness (`/health`, `/health/ready`, `/api/health`, `/api/ready`, `/ready`, `/healthz`, `/livez`, `/readyz`, `/ping`, `kube-probe` e consultas `SELECT 1` / `PING` de readiness) tanto das apps quanto do Traefik.

## 7. Monitoramento externo opcional (Synthetic Monitoring)

O Grafana Cloud Free inclui **100.000 checks/mês** de **Synthetic Monitoring**. Configure checks HTTPS externos (a cada 1–5 min) para `https://autovitrine.store`, `https://api.pontto.online` e `https://api.prompt-expert.online` para detectar indisponibilidade mesmo se todo o cluster ou o Alloy parar.

## Verificação e Smoke Test OTLP

```bash
kubectl -n monitoring get pods,svc -o wide
kubectl top nodes
kubectl top pods -n monitoring
./scripts/check-load-balancers.sh
kubectl get pvc -A

# Conferir logs dos coletores Alloy (sem erros de auth/TLS/MySQL)
kubectl -n monitoring logs -l app.kubernetes.io/instance=k8s-monitoring-alloy-cluster --tail=100
kubectl -n monitoring logs -l app.kubernetes.io/instance=k8s-monitoring-alloy-agent --tail=100

# Smoke test OTLP (envia um span de teste para :4318/v1/traces)
kubectl -n monitoring run otlp-smoke --rm -i --restart=Never --image=curlimages/curl:8.11.1 -- \
  curl -fsS -X POST http://k8s-monitoring-alloy-cluster.monitoring.svc.cluster.local:4318/v1/traces \
  -H 'Content-Type: application/json' \
  -d '{"resourceSpans":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"otel-smoke-test"}}]},"scopeSpans":[{"spans":[{"traceId":"4bf92f3577b34da6a3ce929d0e0e4736","spanId":"00f067aa0ba902b7","name":"smoke-check","kind":2,"startTimeUnixNano":"1700000000000000000","endTimeUnixNano":"1700000000050000000"}]}]}]}'
```

## Cota de séries, rotação e remoção

- **Séries ativas**: acompanhe em **Billing & Usage** e **Cardinality Management** no Grafana Cloud para manter abaixo de **10.000 séries** (orçamento estimado: ~2.500–4.500).
- **Rotação de tokens**: rode `./scripts/set-grafana-cloud-secrets.sh` e reinicie os pods do Alloy (`kubectl -n monitoring rollout restart daemonset/k8s-monitoring-alloy-agent deployment/k8s-monitoring-alloy-cluster`).
- **Remoção limpa**:
  ```bash
  helm uninstall k8s-monitoring -n monitoring
  kubectl delete -f k8s/monitoring/rbac-secrets.yaml
  kubectl delete secret grafana-cloud-credentials mysql-monitoring-credentials -n monitoring
  kubectl delete -f k8s/monitoring/namespace.yaml
  ```
