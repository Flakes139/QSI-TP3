#!/usr/bin/env bash
# =============================================================================
# T08_rtt_com_carga.sh — Sondas de RTT com as 3 classes em simultâneo, sem QoS (passos 5 e 5a)
#
# O que testa: `traffic/run.sh -t DURACAO` (VoIP + vídeo + bulk + 3 sondas)
#   com o tbf e sem VNFs. O bulk TCP enche a fila do tbf (latency 100ms), por
#   isso as 3 sondas (todas BE sem o R2) têm RTT muito acima dos ~0,5 ms sem
#   carga, limitado pelo tamanho da fila, e parecidos entre si; o bulk fica
#   com o que sobra dos 10 Mbit/s; os CSV têm ~DURACAO x 20 linhas.
# Pré-condições: sessão CORE em Start (~40 s, OSPF), sem VNFs ativas.
# Duração: ~50 s.
# Como se executa (VM, fora dos nós):
#   sudo bash /home/core/qsi/testes/T08_rtt_com_carga.sh
# Saída: experiments/testes/<data>/T08.txt, T08/run/ (saída do run.sh) e
#   T08/tbf_*.txt (contadores do tbf antes e depois).
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ------------------------- Critérios de aceitação ---------------------------
DURACAO=30
TAXA_SONDA=20                # pkt/s (o do run.sh)
P50_MIN=10                   # ms: a fila do tbf tem de estar cheia (sem carga ~0,5 ms)
P95_MAX=150                  # ms: limitado pela fila do tbf (latency 100ms) + folga
RAZAO_P50_MAX=3              # max/min do p50 entre as 3 sondas (sem QoS são todas BE)
SONDA_PERDA_MAX=20           # % (alguma perda é possível com a fila cheia)
BULK_MIN=2.0; BULK_MAX=7.0   # Mbit/s recebidos (sobra dos 10 Mbit/s; ~4-4,5 esperado)
VIDEO_MIN=3.5                # Mbit/s recebidos (5 Mbit/s enviados, com alguma perda)
VOIP_MIN=0.08                # Mbit/s recebidos
LINHAS_TOL=0.05              # tolerância relativa nas linhas dos CSV
# ----------------------------------------------------------------------------

iniciar_teste T08 "Sondas de RTT com carga (3 classes, sem QoS)" \
  "$NO_SERVIDOR" "$NO_VOIP" "$NO_VIDEO" "$NO_BULK" "$NO_GARGALO"
garantir_conectividade
garantir_tbf

secao "run.sh -t $DURACAO (todas as classes + 3 sondas)"
OUT="$T_DIR/run"
bash "$BOTTLENECK" --sessao "$SESS" --show </dev/null >"$T_DIR/tbf_antes.txt" 2>&1 || true
rc=0
bash "$RUN" -t "$DURACAO" --sessao "$SESS" --etiqueta teste_T08 --saida "$OUT" </dev/null || rc=$?
bash "$BOTTLENECK" --sessao "$SESS" --show </dev/null >"$T_DIR/tbf_depois.txt" 2>&1 || true

secao "Critérios"
verificar "run.sh com código 0 (foi $rc)" test "$rc" -eq 0
for c in voip video bulk; do
  eval "$(metricas iperf "$OUT/$c.json" C_)"
  verificar "$c.json sem erro${C_ERRO:+ ($C_ERRO)}" test -z "$C_ERRO"
  case "$c" in
    voip)  verificar_num "VoIP: débito recebido (Mbit/s)" "$C_DEBITO" ">=" "$VOIP_MIN"
           info "VoIP: perda ${C_PERDA:-?} %, jitter ${C_JITTER:-?} ms" ;;
    video) verificar_num "Vídeo: débito recebido (Mbit/s)" "$C_DEBITO" ">=" "$VIDEO_MIN"
           info "Vídeo: perda ${C_PERDA:-?} %, jitter ${C_JITTER:-?} ms" ;;
    bulk)  verificar_num "Bulk: débito recebido (Mbit/s)" "$C_DEBITO" entre "$BULK_MIN" "$BULK_MAX"
           info "Bulk: retransmissões ${C_RETRANS:-?}" ;;
  esac
done

ESPERADAS=$((DURACAO * TAXA_SONDA))
LMIN=$(awk -v n="$ESPERADAS" -v t="$LINHAS_TOL" 'BEGIN{printf "%d", n*(1-t)}')
LMAX=$(awk -v n="$ESPERADAS" -v t="$LINHAS_TOL" 'BEGIN{printf "%d", n*(1+t)+1}')
P50S=()
for s in ef af41 be; do
  eval "$(metricas sonda "$OUT/rtt_$s.json" S_)"
  P50S+=("${S_P50:-0}")
  verificar_num "sonda $s: RTT p50 (ms)" "$S_P50" ">=" "$P50_MIN"
  verificar_num "sonda $s: RTT p95 (ms)" "$S_P95" "<=" "$P95_MAX"
  verificar_num "sonda $s: perda (%)" "$S_PERDA" "<=" "$SONDA_PERDA_MAX"
  eval "$(metricas linhas "$OUT/rtt_$s.csv" L_)"
  verificar_num "sonda $s: linhas do CSV" "$L_LINHAS" entre "$LMIN" "$LMAX"
done
eval "$(metricas razao "${P50S[@]}")"
verificar_num "RTT p50 parecidos entre as sondas (max/min)" "$RAZAO" "<=" "$RAZAO_P50_MAX"

eval "$(metricas tbf "$T_DIR/tbf_antes.txt" A_)"
eval "$(metricas tbf "$T_DIR/tbf_depois.txt" D_)"
if [ -n "$A_TBF_DROP" ] && [ -n "$D_TBF_DROP" ]; then
  DROP=$((D_TBF_DROP - A_TBF_DROP))
  if [ "$DROP" -gt 0 ]; then info "descartes no tbf durante o teste: $DROP"
  else aviso "sem descartes no tbf durante o teste (esperavam-se alguns com o bulk TCP)"; fi
else
  aviso "não foi possível ler os contadores do tbf (ver T08/tbf_*.txt)"
fi

terminar
