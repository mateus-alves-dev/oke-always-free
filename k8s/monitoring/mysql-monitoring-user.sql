-- Criação do usuário de monitoramento de privilégio mínimo para o Grafana Alloy
-- no OCI MySQL HeatWave (MySQL.Free).
--
-- Como executar (com WARP conectado):
--   Substitua SUBSTITUA_POR_SENHA_FORTE por uma senha aleatória forte (a mesma
--   que você informará em ./scripts/set-grafana-cloud-secrets.sh) e execute com
--   o usuário administrador (veja README.md › "Acesso ao MySQL").
--
-- Nunca faça commit da senha real neste arquivo.

CREATE USER IF NOT EXISTS 'grafana_exporter'@'%'
  IDENTIFIED BY 'SUBSTITUA_POR_SENHA_FORTE'
  WITH MAX_USER_CONNECTIONS 3;

-- PROCESS: necessário para threads/processlist e status InnoDB.
-- REPLICATION CLIENT: necessário para métricas de replicação/binlog (se aplicável).
GRANT PROCESS, REPLICATION CLIENT ON *.* TO 'grafana_exporter'@'%';

-- Leitura das estatísticas e digests de queries no performance_schema.
GRANT SELECT ON performance_schema.* TO 'grafana_exporter'@'%';

FLUSH PRIVILEGES;

-- Consultas de diagnóstico (somente leitura) para validar privilégios e variáveis:
SHOW GRANTS FOR 'grafana_exporter'@'%';
SHOW VARIABLES WHERE Variable_name IN (
  'performance_schema',
  'slow_query_log',
  'long_query_time',
  'max_connections'
);

-- Teste opcional conectado como `grafana_exporter`:
--   SELECT COUNT(*) FROM performance_schema.events_statements_summary_by_digest;
--   SHOW GLOBAL STATUS LIKE 'Threads_connected';
--   SHOW GLOBAL STATUS LIKE 'Slow_queries';
