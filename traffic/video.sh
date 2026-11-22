#!/usr/bin/env bash
# =============================================================================
# video.sh — Tráfego de vídeo (classe AF41), passo 5
#
# Corre no nó **PC-Video** (10.0.1.11). Fluxo UDP para o Servidor, porta
# 5202/udp, a 5 Mbit/s (vídeo em streaming de taxa constante), com pacotes de
# 1200 B de payload (abaixo da MTU de 1500 B, sem fragmentação). O iperf3 abre
# também um canal de controlo TCP na mesma porta antes de enviar os dados UDP.
# O DSCP não é marcado aqui: é o R2 que o marca pelo destino (passo 12).
#
# Pré-requisito: `traffic/servidor.sh` a correr no Servidor.
#
# Como se executa:
#   a) Pelo lançador (recomendado): `sudo bash /home/core/qsi/traffic/run.sh`.
#   b) No terminal do nó PC-Video no CORE (caminho absoluto):
#          bash /home/core/qsi/traffic/video.sh                # texto no ecrã, 30 s
#          bash /home/core/qsi/traffic/video.sh -t 60 -o /home/core/qsi/experiments/video.json
#   (Na VM o repositório também está em /media/sf_QSI-TP3; qualquer dos dois.)
#
# Opções (por omissão, os valores dos Parâmetros abaixo):
#   -t SEG     duração do envio
#   -o FICH    grava a saída JSON do iperf3 (-J) em FICH; sem -o, texto no ecrã
#   -s IP      IP do Servidor
#   -p PORTA   porta de destino
#   -b TAXA    taxa (formato iperf3: 100K, 5M, ...)
#   -l BYTES   payload UDP
#   -h         esta ajuda
#
# Código de saída: o do iperf3 (0 em sucesso).
# =============================================================================
set -euo pipefail

# ------------------------------- Parâmetros ---------------------------------
CLASSE="Video"
PC_IP="10.0.1.11"                 # IP esperado deste nó (só para aviso)
SERVER_IP="10.0.2.10"
PORT="5202"                       # 5202/udp -> AF41 no R2
RATE="5M"                         # 5 Mbit/s
LEN="1200"                        # payload UDP (B)
DURACAO="30"                      # segundos
INTERVALO="1"                     # relatório do iperf3 a cada N s
# ----------------------------------------------------------------------------

OUT=""
usage() { awk 'NR>2 && /^# =+$/ {exit} NR>2 {sub(/^# ?/, ""); print}' "$0"; }

while getopts ":t:o:s:p:b:l:h" opt; do
  case "$opt" in
    t) DURACAO="$OPTARG" ;;
    o) OUT="$OPTARG" ;;
    s) SERVER_IP="$OPTARG" ;;
    p) PORT="$OPTARG" ;;
    b) RATE="$OPTARG" ;;
    l) LEN="$OPTARG" ;;
    h) usage; exit 0 ;;
    *) echo "Opção inválida: -$OPTARG" >&2; usage >&2; exit 2 ;;
  esac
done

command -v iperf3 >/dev/null 2>&1 || { echo "iperf3 não está instalado neste nó." >&2; exit 2; }
if ! ip -4 -o addr show 2>/dev/null | grep -q " $PC_IP/"; then
  echo "[AVISO] este nó ($(hostname)) não tem o IP $PC_IP; este script é para o PC-$CLASSE." >&2
fi

ARGS=(-c "$SERVER_IP" -p "$PORT" -u -b "$RATE" -l "$LEN" -t "$DURACAO" -i "$INTERVALO")
echo "[$CLASSE] $(hostname) -> $SERVER_IP:$PORT/udp, $RATE, payload $LEN B, $DURACAO s" >&2

if [ -n "$OUT" ]; then
  mkdir -p "$(dirname "$OUT")"
  iperf3 "${ARGS[@]}" -J > "$OUT"
else
  iperf3 "${ARGS[@]}"
fi
