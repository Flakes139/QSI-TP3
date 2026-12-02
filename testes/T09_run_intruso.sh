#!/usr/bin/env bash
# =============================================================================
# T09_run_intruso.sh — run.sh completo com intruso e 2 execuções seguidas (passo 5)
#
# O que testa:
#   1) `traffic/run.sh --intruso -t DUR1` (3 classes + 3 sondas + PC-Intruso):
#      código 0, todos os ficheiros gravados, JSON sem "error", intruso.txt com
#      a linha de resumo. Sem firewall (antes do passo 11) as tentativas do
#      intruso passam (N passaram > 0); o tráfego legítimo não é afetado.
#   2) logo a seguir, sem pausa, `traffic/run.sh -t DUR2` outra vez: código 0 e
#      nenhum "server is busy" (servidor.sh idempotente, iperf3 livres).
#   Critério do intruso (INTRUSO_ESPERADO=auto, por omissão): o teste vê se a
#   firewall do passo 11 está ativa no R1 (cadeia QOS_FW ligada à FORWARD).
#   Inativa (caso normal da bateria, que corre sem VNFs): as tentativas do
#   intruso passam (>= 1). Ativa: 0 tentativas passadas. Pode fixar-se
#   "passa" ou "bloqueado" no topo. O efeito da firewall é testado no T12,
#   que a desativa no fim.
# Pré-condições: sessão CORE em Start (~40 s, OSPF), sem VNFs ativas.
# Duração: ~60 s.
# Como se executa (VM, fora dos nós):
#   sudo bash /home/core/qsi/testes/T09_run_intruso.sh
# Saída: experiments/testes/<data>/T09.txt, T09/run1/ e T09/run2/.
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ------------------------- Critérios de aceitação ---------------------------
DUR1=20                      # s da 1.ª execução (com intruso)
DUR2=10                      # s da 2.ª execução (seguida)
INTRUSO_ESPERADO="auto"      # "auto" (pela firewall do R1), "passa" ou "bloqueado"
FW_CADEIA="QOS_FW"           # cadeia da firewall do passo 11 (vnfs/firewall/)
FICHEIROS=(meta.txt resumo.txt servidor.txt voip.json video.json bulk.json
           rtt_ef.json rtt_af41.json rtt_be.json rtt_ef.csv rtt_af41.csv rtt_be.csv)
# ----------------------------------------------------------------------------

iniciar_teste T09 "run.sh completo com intruso e 2 execuções seguidas" \
  "$NO_SERVIDOR" "$NO_VOIP" "$NO_VIDEO" "$NO_BULK" "$NO_INTRUSO" "$NO_GARGALO" "$NO_FW"
garantir_conectividade
garantir_tbf

if [ "$INTRUSO_ESPERADO" = "auto" ]; then
  FW_OUT="$(no "$NO_FW" iptables -w -S FORWARD </dev/null 2>/dev/null || true)"
  if grep -Eq -- "^-A FORWARD -j $FW_CADEIA\$" <<<"$FW_OUT"; then
    INTRUSO_ESPERADO="bloqueado"
  else
    INTRUSO_ESPERADO="passa"
  fi
  info "firewall do R1 $([ "$INTRUSO_ESPERADO" = bloqueado ] && echo ativa || echo inativa): intruso esperado = $INTRUSO_ESPERADO"
fi

verificar_execucao() {   # $1 = pasta, $2 = código do run.sh, $3 = nome
  local out="$1" rc="$2" nome="$3" f c
  verificar "$nome: run.sh com código 0 (foi $rc)" test "$rc" -eq 0
  for f in "${FICHEIROS[@]}"; do
    verificar "$nome: $f gravado" test -s "$out/$f"
  done
  for c in voip video bulk; do
    eval "$(metricas iperf "$out/$c.json" C_)"
    verificar "$nome: $c.json sem erro${C_ERRO:+ ($C_ERRO)}" test -z "$C_ERRO"
  done
  verificar "$nome: sem 'server is busy'" bash -c "! grep -qis 'server is busy' '$out'/*.json '$out'/*.log '$out'/resumo.txt"
  verificar "$nome: resumo sem [FALHA]" bash -c "! grep -q '\[FALHA\]' '$out/resumo.txt'"
}

secao "1) run.sh --intruso -t $DUR1"
rc1=0
bash "$RUN" --intruso -t "$DUR1" --sessao "$SESS" --etiqueta teste_T09a --saida "$T_DIR/run1" </dev/null || rc1=$?

secao "2) run.sh -t $DUR2 (logo a seguir, sem pausa)"
rc2=0
bash "$RUN" -t "$DUR2" --sessao "$SESS" --etiqueta teste_T09b --saida "$T_DIR/run2" </dev/null || rc2=$?

secao "Critérios"
verificar_execucao "$T_DIR/run1" "$rc1" "1.ª execução"
verificar "1.ª execução: intruso.txt gravado" test -s "$T_DIR/run1/intruso.txt"
eval "$(metricas intruso "$T_DIR/run1/intruso.txt" I_)"
verificar "1.ª execução: linha '=== Resumo' do intruso presente" test -n "$I_PASSARAM"
if [ "$INTRUSO_ESPERADO" = "passa" ]; then
  verificar_num "intruso: tentativas que passaram (sem firewall)" "$I_PASSARAM" ">=" 1
else
  verificar_num "intruso: tentativas que passaram (com firewall)" "$I_PASSARAM" entre 0 0
fi
info "intruso: ${I_PASSARAM:-?} passaram, ${I_BLOQUEADAS:-?} bloqueadas"
verificar_execucao "$T_DIR/run2" "$rc2" "2.ª execução"

terminar
