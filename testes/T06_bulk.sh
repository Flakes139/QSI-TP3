#!/usr/bin/env bash
# =============================================================================
# T06_bulk.sh — Classe Bulk isolada com traffic/run.sh (passo 5)
#
# O que testa: `traffic/run.sh --so bulk -t DURACAO` (só esta classe, mais as
#   3 sondas de RTT, que correm sempre) com o tbf aplicado e sem VNFs:
#   código 0, ficheiros gravados (meta.txt, resumo.txt, bulk.json, rtt_*.json/.csv),
#   JSON do iperf3 sem "error" e métricas dentro do esperado para a classe
#   sozinha no gargalo: TCP a ~9,5 Mbit/s recebidos (enche o gargalo), por isso as sondas têm RTT alto.
# Pré-condições: sessão CORE em Start (~40 s, OSPF). O teste aplica o tbf e
#   o run.sh arranca o Servidor.
# Duração: ~30 s.
# Como se executa (VM, fora dos nós):
#   sudo bash /home/core/qsi/testes/T06_bulk.sh
# Saída: experiments/testes/<data>/T06.txt e T06/run/ (saída do run.sh).
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ------------------------- Critérios de aceitação ---------------------------
DURACAO=10
DEBITO_MIN=8.5; DEBITO_MAX=10.3    # Mbit/s recebidos (4a: 9,53)
# ----------------------------------------------------------------------------

iniciar_teste T06 "Classe Bulk isolada (run.sh --so bulk)" "$NO_SERVIDOR" "$NO_VOIP" "$NO_VIDEO" "$NO_BULK" "$NO_GARGALO"
garantir_conectividade
garantir_tbf

secao "run.sh --so bulk -t $DURACAO"
OUT="$T_DIR/run"
rc=0
bash "$RUN" --so bulk -t "$DURACAO" --sessao "$SESS" --etiqueta teste_T06 --saida "$OUT" </dev/null || rc=$?

secao "Critérios"
verificar "run.sh com código 0 (foi $rc)" test "$rc" -eq 0
for f in meta.txt resumo.txt bulk.json rtt_ef.json rtt_af41.json rtt_be.json rtt_ef.csv rtt_af41.csv rtt_be.csv; do
  verificar "ficheiro $f gravado" test -s "$OUT/$f"
done
verificar "sem 'server is busy' nos JSON/logs" bash -c "! grep -qis 'server is busy' '$OUT'/*.json '$OUT'/*.log"
eval "$(metricas iperf "$OUT/bulk.json" C_)"
verificar "JSON do iperf3 sem erro${C_ERRO:+ ($C_ERRO)}" test -z "$C_ERRO"
verificar_num "débito recebido (Mbit/s)" "$C_DEBITO" entre "$DEBITO_MIN" "$DEBITO_MAX"
info "retransmissões: ${C_RETRANS:-?} (esperado > 0: o TCP enche a fila do tbf)"
for s in ef af41 be; do
  eval "$(metricas sonda "$OUT/rtt_$s.json" S_)"
  verificar_num "sonda $s: pacotes recebidos" "$S_RECEBIDOS" ">=" 1
  info "sonda $s: RTT p50 ${S_P50:-?} ms, p95 ${S_P95:-?} ms, perda ${S_PERDA:-?} %"
done

terminar
