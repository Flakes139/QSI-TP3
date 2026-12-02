#!/usr/bin/env bash
# =============================================================================
# T04_voip.sh — Classe VoIP isolada com traffic/run.sh (passo 5)
#
# O que testa: `traffic/run.sh --so voip -t DURACAO` (só esta classe, mais as
#   3 sondas de RTT, que correm sempre) com o tbf aplicado e sem VNFs:
#   código 0, ficheiros gravados (meta.txt, resumo.txt, voip.json, rtt_*.json/.csv),
#   JSON do iperf3 sem "error" e métricas dentro do esperado para a classe
#   sozinha no gargalo: ~0,1 Mbit/s, perda ~0 %, jitter < 2 ms.
# Pré-condições: sessão CORE em Start (~40 s, OSPF). O teste aplica o tbf e
#   o run.sh arranca o Servidor.
# Duração: ~25 s.
# Como se executa (VM, fora dos nós):
#   sudo bash /home/core/qsi/testes/T04_voip.sh
# Saída: experiments/testes/<data>/T04.txt e T04/run/ (saída do run.sh).
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ------------------------- Critérios de aceitação ---------------------------
DURACAO=10
DEBITO_MIN=0.090; DEBITO_MAX=0.110   # Mbit/s (100 kbit/s)
PERDA_MAX=1.0                        # %
JITTER_MAX=2.0                       # ms (sem carga, sub-ms esperado)
SONDA_PERDA_MAX=1.0                  # % (gargalo vazio)
SONDA_P95_MAX=5.0                    # ms (sem carga ~0,5 ms)
# ----------------------------------------------------------------------------

iniciar_teste T04 "Classe VoIP isolada (run.sh --so voip)" "$NO_SERVIDOR" "$NO_VOIP" "$NO_VIDEO" "$NO_BULK" "$NO_GARGALO"
garantir_conectividade
garantir_tbf

secao "run.sh --so voip -t $DURACAO"
OUT="$T_DIR/run"
rc=0
bash "$RUN" --so voip -t "$DURACAO" --sessao "$SESS" --etiqueta teste_T04 --saida "$OUT" </dev/null || rc=$?

secao "Critérios"
verificar "run.sh com código 0 (foi $rc)" test "$rc" -eq 0
for f in meta.txt resumo.txt voip.json rtt_ef.json rtt_af41.json rtt_be.json rtt_ef.csv rtt_af41.csv rtt_be.csv; do
  verificar "ficheiro $f gravado" test -s "$OUT/$f"
done
verificar "sem 'server is busy' nos JSON/logs" bash -c "! grep -qis 'server is busy' '$OUT'/*.json '$OUT'/*.log"
eval "$(metricas iperf "$OUT/voip.json" C_)"
verificar "JSON do iperf3 sem erro${C_ERRO:+ ($C_ERRO)}" test -z "$C_ERRO"
verificar_num "débito recebido (Mbit/s)" "$C_DEBITO" entre "$DEBITO_MIN" "$DEBITO_MAX"
verificar_num "perda (%)" "$C_PERDA" "<=" "$PERDA_MAX"
verificar_num "jitter (ms)" "$C_JITTER" "<=" "$JITTER_MAX"
for s in ef af41 be; do
  eval "$(metricas sonda "$OUT/rtt_$s.json" S_)"
  verificar_num "sonda $s: perda (%)" "$S_PERDA" "<=" "$SONDA_PERDA_MAX"
  verificar_num "sonda $s: RTT p95 (ms)" "$S_P95" "<=" "$SONDA_P95_MAX"
done
for s in ef af41 be; do
  eval "$(metricas sonda "$OUT/rtt_$s.json" S_)"
  verificar_num "sonda $s: pacotes recebidos" "$S_RECEBIDOS" ">=" 1
  info "sonda $s: RTT p50 ${S_P50:-?} ms, p95 ${S_P95:-?} ms, perda ${S_PERDA:-?} %"
done

terminar
