#!/usr/bin/env bash
# =============================================================================
# T10_baseline.sh — scripts/baseline.sh curto, deteção de VNF ativa e limpeza (passo 6)
#
# O que testa:
#   1) `baseline.sh -n 1 -t DUR -p 0` sem VNFs: código 0, [OK] nas 3 VNFs,
#      pasta com meta.txt, vnfs.txt, tbf_antes/r1/depois, r1/ (JSON e sondas),
#      resumo.txt e agregado.json;
#   2) com uma regra de teste na tabela mangle do R2 (iptables -t mangle -A
#      FORWARD -j RETURN): baseline.sh aborta com código 3 e "[ATIVA] R2-Classifier";
#   3) com a mesma regra e --forcar: código 0 e "--forcar: sim" no meta.txt;
#   4) a regra de teste é removida (também em caso de erro, por trap) e a
#      tabela mangle do R2 fica como estava.
# Pré-condições: sessão CORE em Start (~40 s, OSPF), SEM VNFs ativas (passos
#   11-13 desligados); se houver regras na mangle do R2 o teste dá erro de ambiente.
# Duração: ~75 s.
# Como se executa (VM, fora dos nós):
#   sudo bash /home/core/qsi/testes/T10_baseline.sh
# Saída: experiments/testes/<data>/T10.txt, T10/baseline/ (ensaio curto),
#   T10/baseline_vnf/ (abortado) e T10/baseline_forcar/.
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ------------------------- Critérios de aceitação ---------------------------
DUR=10                       # s do ensaio curto
DUR_FORCAR=5                 # s do ensaio com --forcar
REGRA=(FORWARD -j RETURN)    # regra de teste na mangle do R2 (não altera pacotes)
CODIGO_VNF=3                 # código esperado com VNF ativa
FICHEIROS=(meta.txt vnfs.txt tbf_antes.txt tbf_r1.txt tbf_depois.txt servidor.txt
           resumo.txt agregado.json baseline.log r1/voip.json r1/video.json r1/bulk.json
           r1/rtt_ef.json r1/rtt_af41.json r1/rtt_be.json r1/rtt_ef.csv)
# ----------------------------------------------------------------------------

iniciar_teste T10 "baseline.sh curto, deteção de VNF ativa e limpeza" \
  "$NO_SERVIDOR" "$NO_FW" "$NO_CLS" "$NO_POL" "$NO_GARGALO" "$NO_VOIP" "$NO_VIDEO" "$NO_BULK"
garantir_conectividade

MANGLE_ANTES="$(no "$NO_CLS" iptables -t mangle -S </dev/null 2>&1 || true)"
echo "$MANGLE_ANTES" >"$T_DIR/mangle_antes.txt"
if grep -q '^-A ' <<<"$MANGLE_ANTES"; then
  erro_ambiente "a tabela mangle do R2 já tem regras (VNF do passo 12 ativa?): desativar antes deste teste"
fi

secao "1) baseline.sh -n 1 -t $DUR -p 0 (sem VNFs)"
B1="$T_DIR/baseline"
rc=0; bash "$BASELINE" -n 1 -t "$DUR" -p 0 --sessao "$SESS" --saida "$B1" </dev/null || rc=$?
verificar "baseline.sh com código 0 (foi $rc)" test "$rc" -eq 0
for f in "${FICHEIROS[@]}"; do verificar "$f gravado" test -s "$B1/$f"; done
verificar_num "VNFs com [OK] no baseline.log" "$(grep -cE '^\s*\[OK\] (R1-Firewall|R2-Classifier|R3-Policer)' "$B1/baseline.log" || true)" entre 3 3
verificar "resumo agregado com a comparação com os limites" contem 'Comparação com os limites' "$B1/resumo.txt"

secao "2) Regra de teste na mangle do R2 -> baseline.sh tem de abortar com código $CODIGO_VNF"
ao_sair "while vcmd -c '$SESS/$NO_CLS' -- iptables -t mangle -D ${REGRA[*]}; do :; done"
no "$NO_CLS" iptables -t mangle -A "${REGRA[@]}" </dev/null
info "regra adicionada: iptables -t mangle -A ${REGRA[*]} (no $NO_CLS)"
B2="$T_DIR/baseline_vnf"
rc=0; bash "$BASELINE" -n 1 -t "$DUR_FORCAR" -p 0 --sessao "$SESS" --saida "$B2" </dev/null || rc=$?
verificar "baseline.sh com código $CODIGO_VNF (foi $rc)" test "$rc" -eq "$CODIGO_VNF"
verificar "[ATIVA] R2-Classifier no baseline.log" contem '\[ATIVA\] R2-Classifier' "$B2/baseline.log"
verificar "nenhuma repetição corrida (sem r1/)" test ! -d "$B2/r1"

secao "3) Mesma regra com --forcar -> corre e regista"
B3="$T_DIR/baseline_forcar"
rc=0; bash "$BASELINE" -n 1 -t "$DUR_FORCAR" -p 0 --forcar --sessao "$SESS" --saida "$B3" </dev/null || rc=$?
verificar "baseline.sh --forcar com código 0 (foi $rc)" test "$rc" -eq 0
verificar "meta.txt com '--forcar: sim'" contem '^--forcar: +sim' "$B3/meta.txt"
verificar "meta.txt regista a VNF ativa" contem 'ATIVA: R2-Classifier' "$B3/meta.txt"

secao "4) Limpeza da regra de teste"
while no "$NO_CLS" iptables -t mangle -D "${REGRA[@]}" </dev/null 2>/dev/null; do :; done
MANGLE_DEPOIS="$(no "$NO_CLS" iptables -t mangle -S </dev/null 2>&1 || true)"
echo "$MANGLE_DEPOIS" >"$T_DIR/mangle_depois.txt"
verificar "mangle do R2 igual ao estado inicial" test "$MANGLE_ANTES" = "$MANGLE_DEPOIS"

terminar
