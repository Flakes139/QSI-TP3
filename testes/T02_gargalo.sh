#!/usr/bin/env bash
# =============================================================================
# T02_gargalo.sh — Gargalo de 10 Mbit/s nos dois sentidos com iperf3 (passos 3 e 4a)
#
# O que testa:
#   1) bottleneck.sh aplica o tbf (rate 10Mbit) na eth1 do R4 e é idempotente
#      (aplicar duas vezes deixa um único tbf);
#   2) limite do CORE (bandwidth do l9) presente numa veth do host;
#   3) PC-Bulk -> Servidor (TCP, com tbf): receiver ~9,5 Mbit/s, e os
#      contadores do tbf aumentam;
#   4) Servidor -> PC-Bulk (iperf3 -R, limite do CORE): receiver ~9,6 Mbit/s;
#   5) sem o tbf (bottleneck.sh --off) o sentido clientes -> Servidor fica muito
#      acima de 10 Mbit/s (mostra que o tbf é o que limita esse sentido);
#      no fim o tbf é sempre reposto (trap).
# Pré-condições: sessão CORE em Start (~40 s, OSPF).
# Duração: ~50 s.
# Como se executa (VM, fora dos nós):
#   sudo bash /home/core/qsi/testes/T02_gargalo.sh
# Saída: experiments/testes/<data>/T02.txt e T02/*.json (iperf3 -J), tbf_*.txt.
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ------------------------- Critérios de aceitação ---------------------------
DURACAO=10                 # s por teste iperf3
PORTA=5203                 # servidor iperf3 do bulk (TCP)
SUBIDA_MIN=8.5;  SUBIDA_MAX=10.3     # Mbit/s receiver, clientes -> Servidor, com tbf (4a: 9,53)
DESCIDA_MIN=8.5; DESCIDA_MAX=10.3    # Mbit/s receiver, Servidor -> clientes, limite do CORE (4a: 9,61)
SEM_TBF_MIN=20             # Mbit/s receiver sem tbf (4a: ~654): tem de ficar bem acima de 10
RATE_RE='rate (10Mbit|10000Kbit|10000000bit)([^0-9]|$)'
# ----------------------------------------------------------------------------

iniciar_teste T02 "Gargalo de 10 Mbit/s nos dois sentidos (tbf e limite do CORE)" \
  "$NO_GARGALO" "$NO_BULK" "$NO_SERVIDOR"
garantir_conectividade

# O tbf é sempre reposto no fim, mesmo que o teste falhe a meio
ao_sair "bash '$BOTTLENECK' --sessao '$SESS'"

secao "1) tbf no R4 eth1 (aplicado duas vezes: idempotência)"
rc1=0; bash "$BOTTLENECK" --sessao "$SESS" </dev/null >"$T_DIR/tbf_aplicar1.txt" 2>&1 || rc1=$?
rc2=0; bash "$BOTTLENECK" --sessao "$SESS" </dev/null >"$T_DIR/tbf_aplicar2.txt" 2>&1 || rc2=$?
verificar "bottleneck.sh (1.ª vez) com código 0 (foi $rc1)" test "$rc1" -eq 0
verificar "bottleneck.sh (2.ª vez) com código 0 (foi $rc2)" test "$rc2" -eq 0
QD="$(no "$NO_GARGALO" tc qdisc show dev "$IF_GARGALO" 2>/dev/null || true)"
echo "$QD" | sed 's/^/  /'
N_TBF="$(grep -Ec '^qdisc tbf [0-9a-f]*: root' <<<"$QD" || true)"
verificar_num "qdiscs tbf na raiz da eth1 do R4" "$N_TBF" entre 1 1
verificar "tbf com rate 10Mbit" grep -Eq "$RATE_RE" <<<"$QD"

secao "2) Limite do CORE no host (veth do l9)"
HOST_QD="$(tc qdisc show 2>/dev/null || true)"
DEVS="$(grep -E "$RATE_RE" <<<"$HOST_QD" | grep -o 'dev [^ ]*' | sort -u | tr '\n' ' ' || true)"
verificar "qdisc de 10 Mbit/s numa interface do host: ${DEVS:-nenhuma}" test -n "$DEVS"

garantir_servidor

secao "3) PC-Bulk -> Servidor, TCP ${DURACAO} s, com tbf"
bash "$BOTTLENECK" --sessao "$SESS" --show </dev/null >"$T_DIR/tbf_antes.txt" 2>&1 || true
rc=0; no "$NO_BULK" iperf3 -c "$SERVER_IP" -p "$PORTA" -t "$DURACAO" -J </dev/null >"$T_DIR/subida_tbf.json" 2>"$T_DIR/subida_tbf.log" || rc=$?
bash "$BOTTLENECK" --sessao "$SESS" --show </dev/null >"$T_DIR/tbf_depois.txt" 2>&1 || true
eval "$(metricas iperf "$T_DIR/subida_tbf.json" UP_)"
verificar "iperf3 sem erro (código $rc${UP_ERRO:+, $UP_ERRO})" test "$rc" -eq 0 -a -z "$UP_ERRO"
verificar_num "débito receiver (Mbit/s)" "$UP_DEBITO" entre "$SUBIDA_MIN" "$SUBIDA_MAX"
info "retransmissões: ${UP_RETRANS:-?}"
eval "$(metricas tbf "$T_DIR/tbf_antes.txt" A_)"
eval "$(metricas tbf "$T_DIR/tbf_depois.txt" D_)"
DELTA=""
[ -n "$A_TBF_PKT" ] && [ -n "$D_TBF_PKT" ] && DELTA=$((D_TBF_PKT - A_TBF_PKT))
verificar_num "pacotes que passaram no tbf durante o teste" "$DELTA" ">=" 1000
info "descartes no tbf: antes ${A_TBF_DROP:-?}, depois ${D_TBF_DROP:-?}"

secao "4) Servidor -> PC-Bulk (iperf3 -R), TCP ${DURACAO} s, limite do CORE"
rc=0; no "$NO_BULK" iperf3 -c "$SERVER_IP" -p "$PORTA" -t "$DURACAO" -R -J </dev/null >"$T_DIR/descida.json" 2>"$T_DIR/descida.log" || rc=$?
eval "$(metricas iperf "$T_DIR/descida.json" DN_)"
verificar "iperf3 -R sem erro (código $rc${DN_ERRO:+, $DN_ERRO})" test "$rc" -eq 0 -a -z "$DN_ERRO"
verificar_num "débito receiver (Mbit/s)" "$DN_DEBITO" entre "$DESCIDA_MIN" "$DESCIDA_MAX"

secao "5) PC-Bulk -> Servidor sem tbf (bottleneck.sh --off), TCP ${DURACAO} s"
bash "$BOTTLENECK" --sessao "$SESS" --off </dev/null >"$T_DIR/tbf_off.txt" 2>&1 || true
rc=0; no "$NO_BULK" iperf3 -c "$SERVER_IP" -p "$PORTA" -t "$DURACAO" -J </dev/null >"$T_DIR/subida_sem_tbf.json" 2>"$T_DIR/subida_sem_tbf.log" || rc=$?
eval "$(metricas iperf "$T_DIR/subida_sem_tbf.json" NT_)"
verificar "iperf3 sem erro (código $rc${NT_ERRO:+, $NT_ERRO})" test "$rc" -eq 0 -a -z "$NT_ERRO"
verificar_num "débito receiver sem tbf (Mbit/s)" "$NT_DEBITO" ">=" "$SEM_TBF_MIN"

secao "Repor o tbf"
rc=0; bash "$BOTTLENECK" --sessao "$SESS" </dev/null >"$T_DIR/tbf_reposto.txt" 2>&1 || rc=$?
verificar "tbf reposto (código $rc)" test "$rc" -eq 0

terminar
