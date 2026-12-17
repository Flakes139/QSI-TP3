#!/usr/bin/env bash
# =============================================================================
# T16_grafana.sh — Prometheus + Grafana em Docker (passo 14b)
#
# O que testa (monitoring/monitoring.sh, na VM):
#   1) monitoring.sh ativar: código 0; `estado` com 0; o exporter da cadeia
#      (porta 9102) responde com qsi_exporter_up 1 e encontra a sessão CORE;
#   2) SEM a cadeia (baseline), run.sh -t RUN_T: o Prometheus recebe as 3
#      sondas ao vivo (qsi_sonda_ativa = 1), o RTT EF p50 e o R3 aparece
#      inativo (qsi_vnf_ativa = 0);
#   3) COM a cadeia (cadeia.sh ativar), run.sh -t RUN_T: os 2 targets UP
#      (r4-monitor e cadeia), R2 e R3 ativos, débito AF41 no R3 ~5 Mbit/s,
#      débito por classe no R4 > 0, RTT EF p50 abaixo de EF_QOS_MAX e menor
#      do que na baseline;
#   4) Grafana: /api/health ok e o painel qsi-qos provisionado com os painéis;
#   5) monitoring.sh desativar: código 0, `estado` com 3, sem contentores.
# No fim (trap) desliga o painel e a cadeia.
#
# Pré-condições: sessão CORE em Start (~40 s); Docker na VM com as imagens
#   (primeira vez: Internet para o docker pull, ou correr antes
#   `sudo bash monitoring/monitoring.sh ativar`); portas 3000, 9090, 9101 e
#   9102 livres; NetfilterQueue (a cadeia ativa o classificador).
# Duração: ~2 min (mais o pull das imagens na primeira vez).
# Como se executa (VM, fora dos nós):
#   sudo bash /home/core/qsi/testes/T16_grafana.sh
#   sudo bash /home/core/qsi/testes/correr_todos.sh T16
# Saída: experiments/testes/<data>/T16.txt e T16/ (métricas, respostas do
#   Prometheus e do Grafana, run_base/ e run_qos/).
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ------------------------- Critérios de aceitação ---------------------------
MONIT="$REPO_ROOT/monitoring/monitoring.sh"
CADEIA="$REPO_ROOT/scripts/cadeia.sh"
PROM="http://127.0.0.1:9090"
GRAF="http://127.0.0.1:3000"
RUN_T=25                 # s de cada run.sh
ESPERA_Q=15              # s depois do arranque do run.sh até às consultas
AF41_MIN=4000000; AF41_MAX=6000000    # bit/s da classe AF41 no R3 (vídeo 5 Mbit/s)
EF_QOS_MAX=5             # ms, RTT EF p50 com a cadeia
N_PAINEIS_MIN=6
# ----------------------------------------------------------------------------

iniciar_teste T16 "Prometheus + Grafana em Docker (passo 14b)" \
  "$NO_SERVIDOR" "$NO_VOIP" "$NO_VIDEO" "$NO_BULK" "$NO_CLS" "$NO_POL" "$NO_GARGALO"
for f in "$MONIT" "$CADEIA" "$REPO_ROOT/monitoring/exporter_cadeia.py"; do [ -f "$f" ] || erro_ambiente "não existe $f"; done
command -v docker >/dev/null 2>&1 || erro_ambiente "Docker não instalado (sudo apt-get install -y docker.io docker-compose)"
docker info >/dev/null 2>&1 || erro_ambiente "o daemon do Docker não responde (sudo systemctl start docker)"

monit()  { bash "$MONIT" "$@" </dev/null; }
cadeia() { bash "$CADEIA" "$@" --sessao "$SESS" </dev/null; }
# pq EXPR -> valor da 1.ª série de uma consulta instantânea ao Prometheus (vazio se não houver)
pq() {
  python3 - "$PROM" "$1" <<'EOF' 2>/dev/null || true
import json, sys, urllib.parse, urllib.request
url = sys.argv[1] + "/api/v1/query?" + urllib.parse.urlencode({"query": sys.argv[2]})
r = json.load(urllib.request.urlopen(url, timeout=5))["data"]["result"]
if r:
    print(r[0]["value"][1])
EOF
}
obter() { python3 -c 'import sys,urllib.request; sys.stdout.write(urllib.request.urlopen(sys.argv[1], timeout=5).read().decode())' "$1" 2>/dev/null || true; }
correr_trafego() {   # correr_trafego PASTA -> run.sh em background, PID em RUN_PID
  bash "$RUN" -t "$RUN_T" --saida "$1" --etiqueta "T16_$(basename "$1")" --sessao "$SESS" </dev/null >"$1.txt" 2>&1 &
  RUN_PID=$!
}

ao_sair "bash '$MONIT' desativar"
ao_sair "bash '$CADEIA' desativar --sessao '$SESS'"
garantir_conectividade
garantir_tbf
garantir_servidor

secao "1) monitoring.sh ativar"
cadeia desativar >/dev/null 2>&1 || true
rc=0; monit ativar 2>&1 | sed 's/^/  /' || rc=${PIPESTATUS[0]}
verificar "monitoring.sh ativar com código 0 (foi $rc)" test "$rc" -eq 0
[ "$rc" -eq 0 ] || terminar
rc=0; monit estado >"$T_DIR/estado_ativo.txt" 2>&1 || rc=$?
verificar "monitoring.sh estado com código 0 (foi $rc)" test "$rc" -eq 0
obter http://127.0.0.1:9102/metrics >"$T_DIR/metricas_cadeia_inicio.txt"
verificar "exporter da cadeia: qsi_exporter_up 1" contem '^qsi_exporter_up 1' "$T_DIR/metricas_cadeia_inicio.txt"
verificar "exporter da cadeia encontrou a sessão CORE" contem '^qsi_sessao_encontrada 1' "$T_DIR/metricas_cadeia_inicio.txt"

secao "2) Sem a cadeia (baseline): run.sh -t $RUN_T"
correr_trafego "$T_DIR/run_base"
sleep "$ESPERA_Q"
N_SONDAS="$(pq 'sum(qsi_sonda_ativa)')"
RTT_BASE="$(pq 'avg_over_time(qsi_sonda_rtt_ms{classe="ef",estat="p50"}[10s])')"
R3_BASE="$(pq 'qsi_vnf_ativa{vnf="R3-Policer"}')"
obter http://127.0.0.1:9102/metrics >"$T_DIR/metricas_cadeia_base.txt"
wait "$RUN_PID" || true
verificar_num "sondas ao vivo no Prometheus" "$N_SONDAS" entre 3 3
verificar_num "RTT EF p50 sem QoS (ms)" "$RTT_BASE" ">=" 0
verificar_num "R3 inativo no painel" "$R3_BASE" entre 0 0

secao "3) Com a cadeia: cadeia.sh ativar e run.sh -t $RUN_T"
rc=0; cadeia ativar >"$T_DIR/cadeia_ativar.txt" 2>&1 || rc=$?
verificar "cadeia.sh ativar com código 0 (foi $rc)" test "$rc" -eq 0
correr_trafego "$T_DIR/run_qos"
sleep "$ESPERA_Q"
obter "$PROM/api/v1/targets" >"$T_DIR/prometheus_targets.json"
N_UP="$(pq 'sum(up)')"
R2="$(pq 'qsi_vnf_ativa{vnf="R2-Classifier"}')"
R3="$(pq 'qsi_vnf_ativa{vnf="R3-Policer"}')"
AF41="$(pq 'rate(qsi_r3_class_bytes_total{classe="AF41"}[10s]) * 8')"
R4_AF41="$(pq 'rate(qos_class_bytes_total{oif="eth1",class="AF41"}[10s]) * 8')"
RTT_QOS="$(pq 'avg_over_time(qsi_sonda_rtt_ms{classe="ef",estat="p50"}[10s])')"
obter http://127.0.0.1:9102/metrics >"$T_DIR/metricas_cadeia_qos.txt"
obter http://127.0.0.1:9101/metrics >"$T_DIR/metricas_r4_qos.txt"
wait "$RUN_PID" || true
verificar_num "targets UP no Prometheus (r4-monitor e cadeia)" "$N_UP" entre 2 2
verificar_num "R2 ativo no painel" "$R2" entre 1 1
verificar_num "R3 ativo no painel" "$R3" entre 1 1
verificar_num "débito AF41 no R3 (bit/s)" "$AF41" entre "$AF41_MIN" "$AF41_MAX"
verificar_num "débito AF41 à saída do R4 (bit/s)" "$R4_AF41" ">=" 1000000
verificar_num "RTT EF p50 com QoS (ms)" "$RTT_QOS" "<=" "$EF_QOS_MAX"
if _num "$RTT_BASE" && _num "$RTT_QOS"; then
  verificar "RTT EF com QoS ($RTT_QOS ms) menor do que sem QoS ($RTT_BASE ms)" \
    awk -v a="$RTT_QOS" -v b="$RTT_BASE" 'BEGIN { exit !(a < b) }'
fi

secao "4) Grafana"
obter "$GRAF/api/health" >"$T_DIR/grafana_health.json"
verificar "Grafana /api/health ok" contem '"database": *"ok"' "$T_DIR/grafana_health.json"
obter "$GRAF/api/dashboards/uid/qsi-qos" >"$T_DIR/grafana_painel.json"
N_PAINEIS="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["dashboard"]["panels"]))' "$T_DIR/grafana_painel.json" 2>/dev/null || true)"
verificar_num "painel qsi-qos provisionado: painéis" "$N_PAINEIS" ">=" "$N_PAINEIS_MIN"

secao "5) monitoring.sh desativar"
cadeia desativar >/dev/null 2>&1 || true
rc=0; monit desativar 2>&1 | sed 's/^/  /' || rc=${PIPESTATUS[0]}
verificar "monitoring.sh desativar com código 0 (foi $rc)" test "$rc" -eq 0
rc=0; monit estado >"$T_DIR/estado_inativo.txt" 2>&1 || rc=$?
verificar "monitoring.sh estado com código 3 (foi $rc)" test "$rc" -eq 3
N_CONT="$(docker ps -q --filter name=qsi- | wc -l)"
verificar_num "contentores qsi-* a correr" "$N_CONT" entre 0 0

info "resumo: RTT EF p50 sem QoS ${RTT_BASE:-?} ms, com QoS ${RTT_QOS:-?} ms; AF41 no R3 ${AF41:-?} bit/s"
terminar
