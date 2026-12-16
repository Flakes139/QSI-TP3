#!/usr/bin/env bash
# =============================================================================
# teste.sh — Teste isolado da VNF Monitorização no R4 (passo 14)
#
# Atalho para testes/T15_monitor.sh (bateria de testes do passo 8a): ativa o
# monitor 2 vezes (idempotente), lê /metrics via vcmd e pelo proxy da VM,
# liga a cadeia completa R1 -> R2 -> R3 -> R4 (scripts/cadeia.sh), corre o
# run.sh com --monitor e compara os contadores por classe com o tráfego
# gerado, e desativa tudo no fim (também em caso de erro). Corre num terminal
# da VM, FORA dos nós, com a sessão em Start.
#
# Como se executa:
#   sudo bash /home/core/qsi/vnfs/monitor/teste.sh
#   (equivale a: sudo bash /home/core/qsi/testes/correr_todos.sh T15)
#
# Resultados: experiments/testes/<AAAAMMDD_HHMMSS>/T15.txt e T15/.
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../testes" && pwd)/T15_monitor.sh" "$@"
