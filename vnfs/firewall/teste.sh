#!/usr/bin/env bash
# =============================================================================
# teste.sh — Teste isolado da VNF Controlo de Acesso (passo 11)
#
# Atalho para testes/T12_firewall.sh (bateria de testes do passo 8a): ativa a
# firewall, verifica o efeito nos PCs legítimos e no PC-Intruso, corre o
# check_connectivity.sh --firewall e desativa a firewall no fim (também em caso
# de erro). Corre num terminal da VM, FORA dos nós, com a sessão em Start.
#
# Como se executa:
#   sudo bash /home/core/qsi/vnfs/firewall/teste.sh
#   (equivale a: sudo bash /home/core/qsi/testes/correr_todos.sh T12)
#
# Resultados: experiments/testes/<AAAAMMDD_HHMMSS>/T12.txt e T12/.
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../testes" && pwd)/T12_firewall.sh" "$@"
