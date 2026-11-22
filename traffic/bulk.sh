#!/usr/bin/env bash
# =============================================================================
# bulk.sh — Tráfego bulk / best-effort (classe BE), passo 5
#
# Corre no nó **PC-Bulk** (10.0.1.12). Fluxo TCP sem limite de taxa para o
# Servidor, porta 5203/tcp: o TCP tenta ocupar toda a capacidade disponível e
# enche a fila do gargalo, que é o que provoca a degradação do VoIP e do vídeo
# na baseline. O DSCP não é marcado aqui (BE pelo R2, passo 12).
#
# Pré-requisito: `traffic/servidor.sh` a correr no Servidor.
#
# Como se executa:
#   a) Pelo lançador (recomendado): `sudo bash /home/core/qsi/traffic/run.sh`
#      (que arranca o bulk uns segundos antes das outras classes).
#   b) No terminal do nó PC-Bulk no CORE (caminho absoluto):
#          bash /home/core/qsi/traffic/bulk.sh                 # texto no ecrã, 30 s
#          bash /home/core/qsi/traffic/bulk.sh -t 60 -o /home/core/qsi/experiments/bulk.json
#   (Na VM o repositório também está em /media/sf_QSI-TP3; qualquer dos dois.)
#
# Opções (por omissão, os valores dos Parâmetros abaixo):
#   -t SEG     duração do envio
#   -o FICH    grava a saída JSON do iperf3 (-J) em FICH; sem -o, texto no ecrã
#   -s IP      IP do Servidor
#   -p PORTA   porta de destino
#   -b TAXA    limite de taxa (0 = sem limite, valor por omissão)
#   -P N       número de fluxos TCP em paralelo
#   -h         esta ajuda
#
# Código de saída: o do iperf3 (0 em sucesso).
# =============================================================================
set -euo pipefail

# ------------------------------- Parâmetros ---------------------------------
CLASSE="Bulk"
PC_IP="10.0.1.12"                 # IP esperado deste nó (só para aviso)
SERVER_IP="10.0.2.10"
PORT="5203"                       # 5203/tcp -> BE no R2
RATE="0"                          # 0 = sem limite (TCP ocupa o que houver)
PARALELO="1"                      # fluxos TCP em paralelo
DURACAO="30"                      # segundos
INTERVALO="1"                     # relatório do iperf3 a cada N s
# ----------------------------------------------------------------------------

OUT=""
usage() { awk 'NR>2 && /^# =+$/ {exit} NR>2 {sub(/^# ?/, ""); print}' "$0"; }

while getopts ":t:o:s:p:b:P:h" opt; do
  case "$opt" in
    t) DURACAO="$OPTARG" ;;
    o) OUT="$OPTARG" ;;
    s) SERVER_IP="$OPTARG" ;;
    p) PORT="$OPTARG" ;;
    b) RATE="$OPTARG" ;;
    P) PARALELO="$OPTARG" ;;
    h) usage; exit 0 ;;
    *) echo "Opção inválida: -$OPTARG" >&2; usage >&2; exit 2 ;;
  esac
done

command -v iperf3 >/dev/null 2>&1 || { echo "iperf3 não está instalado neste nó." >&2; exit 2; }
if ! ip -4 -o addr show 2>/dev/null | grep -q " $PC_IP/"; then
  echo "[AVISO] este nó ($(hostname)) não tem o IP $PC_IP; este script é para o PC-$CLASSE." >&2
fi

ARGS=(-c "$SERVER_IP" -p "$PORT" -t "$DURACAO" -i "$INTERVALO" -P "$PARALELO")
[ "$RATE" != "0" ] && ARGS+=(-b "$RATE")
TAXA_TXT="$RATE"; [ "$RATE" = "0" ] && TAXA_TXT="sem limite"
echo "[$CLASSE] $(hostname) -> $SERVER_IP:$PORT/tcp, taxa $TAXA_TXT, $PARALELO fluxo(s), $DURACAO s" >&2

if [ -n "$OUT" ]; then
  mkdir -p "$(dirname "$OUT")"
  iperf3 "${ARGS[@]}" -J > "$OUT"
else
  iperf3 "${ARGS[@]}"
fi
