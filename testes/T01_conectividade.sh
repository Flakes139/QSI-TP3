#!/usr/bin/env bash
# =============================================================================
# T01_conectividade.sh — Topologia, OSPF e conectividade (passos 2, 3, 4)
#
# O que testa: aplica o tbf do gargalo (scripts/bottleneck.sh) e corre o
#   scripts/check_connectivity.sh (IPs de todos os nós, ip_forward, rotas
#   OSPF, próximo salto ao longo da cadeia R1 -> R2 -> R3 -> R4, vizinhos OSPF
#   Full, pings de todos os PCs ao Servidor, tbf no R4 e limite do CORE no
#   host). Sem firewall (antes do passo 11) o PC-Intruso ainda chega ao Servidor.
# Pré-condições: sessão CORE em Start há ~40 s (OSPF convergido).
# Duração: ~20 s.
# Como se executa (VM, fora dos nós):
#   sudo bash /home/core/qsi/testes/T01_conectividade.sh
# Saída: experiments/testes/<AAAAMMDD_HHMMSS>/T01.txt e T01/check.txt.
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ------------------------- Critérios de aceitação ---------------------------
OK_MIN=61          # linhas [OK] esperadas com o tbf (check_20261122_021317.txt: 61 OK)
FALHAS_MAX=0
AVISOS_MAX=0       # sem tbf haveria 1 AVISO; o teste aplica-o antes
ROUTERS_OSPF=4     # R1..R4 com todos os vizinhos OSPF em Full
# ----------------------------------------------------------------------------

iniciar_teste T01 "Topologia, OSPF e conectividade (check_connectivity.sh)" "${NOS_TODOS[@]}"

secao "Gargalo"
garantir_tbf

secao "check_connectivity.sh (o output completo fica em T01/check.txt)"
rc=0
bash "$CHECK_CONN" --sessao "$SESS" --no-save </dev/null >"$T_DIR/check.txt" 2>&1 || rc=$?
grep -E '^\s*\[(FALHA|AVISO)\]|^=== Resumo' "$T_DIR/check.txt" | sed 's/^/  /' || true

RES="$(grep -E '^=== Resumo:' "$T_DIR/check.txt" | tail -1 || true)"
N_OK="$(sed -nE 's/.*Resumo: ([0-9]+) OK.*/\1/p' <<<"$RES")"
N_F="$(sed -nE 's/.* ([0-9]+) FALHA.*/\1/p' <<<"$RES")"
N_A="$(sed -nE 's/.* ([0-9]+) AVISO.*/\1/p' <<<"$RES")"

secao "Critérios"
verificar "check_connectivity.sh terminou com código 0 (foi $rc)" test "$rc" -eq 0
verificar "linha de resumo presente" test -n "$RES"
verificar_num "verificações [OK]" "$N_OK" ">=" "$OK_MIN"
verificar_num "verificações [FALHA]" "$N_F" "<=" "$FALHAS_MAX"
verificar_num "verificações [AVISO]" "$N_A" "<=" "$AVISOS_MAX"
N_OSPF="$(grep -Ec '\[OK\] +OSPF: [0-9]+ vizinho' "$T_DIR/check.txt" || true)"
verificar_num "routers com os vizinhos OSPF Full esperados" "$N_OSPF" ">=" "$ROUTERS_OSPF"
verificar "tbf de 10 Mbit/s no R4 eth1 detetado" contem '\[OK\].*tbf de 10 Mbit/s' "$T_DIR/check.txt"
verificar "limite de 10 Mbit/s do CORE no host detetado" contem '\[OK\].*limite de 10 Mbit/s aplicado pelo CORE' "$T_DIR/check.txt"

terminar
