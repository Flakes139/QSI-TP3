#!/usr/bin/env bash
# =============================================================================
# T07_rtt_sem_carga.sh — Sondas de RTT sem carga (passo 5a)
#
# O que testa: arranca o Servidor (servidor.sh, com o eco em 5211-5213/udp) e
#   corre as 3 sondas ao mesmo tempo, sem mais tráfego, diretamente com
#   traffic/rtt_probe.py (PC-VoIP -> 5211 EF, PC-Video -> 5212 AF41,
#   PC-Bulk -> 5213 BE). Com o gargalo vazio o RTT tem de ficar perto do
#   ping de referência (~0,45 ms, ping_voip_sem_carga_20261122.txt), sem
#   perdas, e o CSV tem uma linha por pacote enviado.
# Pré-condições: sessão CORE em Start (~40 s, OSPF), nenhum tráfego a correr.
# Duração: ~25 s.
# Como se executa (VM, fora dos nós):
#   sudo bash /home/core/qsi/testes/T07_rtt_sem_carga.sh
# Saída: experiments/testes/<data>/T07.txt e T07/rtt_<classe>.csv/.json/.log.
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ------------------------- Critérios de aceitação ---------------------------
DURACAO=15                   # s
TAXA=20                      # pacotes/s (o mesmo que o run.sh)
TAMANHO=64                   # bytes
PERDA_MAX=1.0                # %
P50_MAX=2.0                  # ms (referência do ping: 0,489 ms)
P95_MAX=5.0                  # ms
JITTER_MAX=1.0               # ms
LINHAS_TOL=0.05              # tolerância relativa no número de pacotes (DURACAO x TAXA)
declare -A SONDA_NO=([ef]="$NO_VOIP" [af41]="$NO_VIDEO" [be]="$NO_BULK")
# ----------------------------------------------------------------------------

iniciar_teste T07 "Sondas de RTT sem carga" "$NO_SERVIDOR" "$NO_VOIP" "$NO_VIDEO" "$NO_BULK"
garantir_conectividade
garantir_servidor

secao "3 sondas em simultâneo, $DURACAO s, $TAXA pkt/s, $TAMANHO B"
declare -A PID=()
for s in ef af41 be; do
  no "${SONDA_NO[$s]}" python3 "$RTT_PROBE" cliente --classe "$s" -s "$SERVER_IP" -r "$TAXA" \
     -l "$TAMANHO" -t "$DURACAO" --csv "$T_DIR/rtt_$s.csv" --json "$T_DIR/rtt_$s.json" \
     </dev/null 2>"$T_DIR/rtt_$s.log" &
  PID[$s]=$!
done
declare -A RC=()
for s in ef af41 be; do
  RC[$s]=0; wait "${PID[$s]}" || RC[$s]=$?
done

secao "Critérios"
ESPERADAS=$((DURACAO * TAXA))
LMIN=$(awk -v n="$ESPERADAS" -v t="$LINHAS_TOL" 'BEGIN{printf "%d", n*(1-t)}')
LMAX=$(awk -v n="$ESPERADAS" -v t="$LINHAS_TOL" 'BEGIN{printf "%d", n*(1+t)+1}')
for s in ef af41 be; do
  echo "  sonda $s (${SONDA_NO[$s]}): $(cat "$T_DIR/rtt_$s.log" 2>/dev/null | tail -1)"
  verificar "sonda $s: código 0 (foi ${RC[$s]})" test "${RC[$s]}" -eq 0
  eval "$(metricas sonda "$T_DIR/rtt_$s.json" S_)"
  verificar_num "sonda $s: perda (%)" "$S_PERDA" "<=" "$PERDA_MAX"
  verificar_num "sonda $s: RTT p50 (ms)" "$S_P50" "<=" "$P50_MAX"
  verificar_num "sonda $s: RTT p95 (ms)" "$S_P95" "<=" "$P95_MAX"
  verificar_num "sonda $s: jitter (ms)" "$S_JITTER" "<=" "$JITTER_MAX"
  eval "$(metricas linhas "$T_DIR/rtt_$s.csv" L_)"
  verificar_num "sonda $s: linhas do CSV" "$L_LINHAS" entre "$LMIN" "$LMAX"
done

terminar
