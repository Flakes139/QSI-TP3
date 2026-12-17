#!/usr/bin/env bash
# =============================================================================
# monitoring.sh — Prometheus + Grafana em Docker (passo 14b)
#
# Corre na VM, FORA dos nós, como root. Liga o painel ao vivo da cadeia:
#   1) exporter da cadeia (exporter_cadeia.py) na VM, porta 9102: R2, R3,
#      tbf do gargalo e sondas de RTT, por vcmd;
#   2) Prometheus (9090) e Grafana (3000) em Docker, com network_mode: host,
#      a ler 127.0.0.1:9101 (exporter do R4, arrancado pelo monitor.sh /
#      cadeia.sh) e 127.0.0.1:9102.
# O painel funciona com e sem as VNFs: sem a cadeia vê-se a baseline (RTT e
# descartes no gargalo); com a cadeia veem-se também as classes do R3.
#
#   sudo bash /home/core/qsi/monitoring/monitoring.sh ativar
#   sudo bash /home/core/qsi/monitoring/monitoring.sh estado
#   sudo bash /home/core/qsi/monitoring/monitoring.sh desativar [--apagar-dados]
# Depois: abrir http://<IP da VM>:3000 (painel "QSI-TP3 — QoS na cadeia de VNFs")
# e pôr tráfego a correr, ex.: sudo bash traffic/run.sh -t 120
#
# Primeira vez: instalar o Docker na VM (precisa de Internet):
#   sudo apt-get install -y docker.io docker-compose
#
# Código de saída: 0 sucesso, 1 não ficou como esperado, 2 erro de
# utilização/ambiente, 3 (só estado) inativo.
# =============================================================================
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXP="$DIR/exporter_cadeia.py"
URL_CADEIA="http://127.0.0.1:9102/metrics"
URL_R4="http://127.0.0.1:9101/metrics"
URL_PROM="http://127.0.0.1:9090"
URL_GRAF="http://127.0.0.1:3000"
ESPERA=60                                 # s à espera do Prometheus e do Grafana

ACAO="${1:-}"; APAGAR=0
[ "${2:-}" = "--apagar-dados" ] && APAGAR=1
usage() { awk 'NR>2 && /^# =+$/ {exit} NR>2 {sub(/^# ?/, ""); print}' "$0"; }
case "$ACAO" in ativar|desativar|estado) ;;
  -h|--help) usage; exit 0 ;;
  "") usage >&2; exit 2 ;;
  *) echo "Ação desconhecida: $ACAO (ativar | desativar | estado)" >&2; exit 2 ;;
esac
[ "$EUID" -eq 0 ] || { echo "É preciso root: sudo bash $0 $ACAO" >&2; exit 2; }

# docker compose (v2) ou docker-compose (v1, Ubuntu 20.04)
if docker compose version >/dev/null 2>&1; then COMPOSE=(docker compose)
elif command -v docker-compose >/dev/null 2>&1; then COMPOSE=(docker-compose)
else echo "Docker Compose não encontrado. Instalar: sudo apt-get install -y docker.io docker-compose" >&2; exit 2; fi
compose() { (cd "$DIR" && "${COMPOSE[@]}" -p qsi "$@"); }

# http_ok URL [texto]: 0 se responde 200 (e contém o texto, se dado)
http_ok() {
  python3 - "$1" "${2:-}" <<'EOF' 2>/dev/null
import sys, urllib.request
try:
    corpo = urllib.request.urlopen(sys.argv[1], timeout=5).read().decode("utf-8", "replace")
except Exception:
    sys.exit(1)
sys.exit(0 if sys.argv[2] in corpo else 1)
EOF
}
esperar() { local i; for i in $(seq 1 "$ESPERA"); do http_ok "$@" && return 0; sleep 1; done; return 1; }
alvos() {   # estado dos targets do Prometheus, uma linha por job
  python3 - "$URL_PROM/api/v1/targets" <<'EOF' 2>/dev/null || echo "  (Prometheus sem resposta)"
import json, sys, urllib.request
for t in json.load(urllib.request.urlopen(sys.argv[1], timeout=5))["data"]["activeTargets"]:
    print("  %-12s %-5s %s %s" % (t["labels"]["job"], t["health"], t["scrapeUrl"], t.get("lastError") or ""))
EOF
}
ip_vm() { hostname -I 2>/dev/null | awk '{print $1}'; }

case "$ACAO" in
  ativar)
    python3 "$EXP" servir --daemon || { echo "[FALHA] o exporter da cadeia não arrancou (porta 9102 ocupada? log: /tmp/qsi-mon/cadeia.log)" >&2; exit 1; }
    esperar "$URL_CADEIA" "qsi_exporter_up 1" || { echo "[FALHA] o exporter da cadeia não responde em $URL_CADEIA" >&2; exit 1; }
    echo "[OK] exporter da cadeia em $URL_CADEIA"
    if http_ok "$URL_R4" "qos_exporter_up 1"; then echo "[OK] exporter do R4 responde em $URL_R4"
    else echo "[AVISO] exporter do R4 sem resposta em $URL_R4 (sobe com cadeia.sh ativar ou monitor.sh ativar); o resto do painel funciona"; fi
    compose up -d
    esperar "$URL_PROM/-/ready" || { echo "[FALHA] o Prometheus não respondeu em $ESPERA s ($URL_PROM)" >&2; exit 1; }
    esperar "$URL_GRAF/api/health" '"ok"' || { echo "[FALHA] o Grafana não respondeu em $ESPERA s ($URL_GRAF)" >&2; exit 1; }
    echo "[OK] Prometheus em http://$(ip_vm):9090 e Grafana em http://$(ip_vm):3000 (painel QSI-TP3; admin/admin para editar)"
    ;;
  desativar)
    if [ "$APAGAR" -eq 1 ]; then compose down -v; else compose down; fi
    python3 "$EXP" parar
    echo "[OK] painel desligado$([ "$APAGAR" -eq 1 ] && echo ', dados do Prometheus e do Grafana apagados')"
    ;;
  estado)
    N=0
    echo "== exporter da cadeia";  python3 "$EXP" estado | sed 's/^/  /' && http_ok "$URL_CADEIA" "qsi_exporter_up 1" && N=$((N + 1)) || true
    echo "== contentores";         compose ps 2>&1 | sed 's/^/  /' || true
    echo "== Prometheus (targets)"; if http_ok "$URL_PROM/-/ready"; then N=$((N + 1)); alvos; else echo "  sem resposta"; fi
    echo "== Grafana";             if http_ok "$URL_GRAF/api/health" '"ok"'; then N=$((N + 1)); echo "  ok em http://$(ip_vm):3000"; else echo "  sem resposta"; fi
    case "$N" in 3) echo "ESTADO: ativo"; exit 0 ;; 0) echo "ESTADO: inativo"; exit 3 ;;
                 *) echo "ESTADO: incompleto ($N/3 partes a responder)"; exit 1 ;; esac
    ;;
esac
