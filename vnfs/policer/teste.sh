#!/usr/bin/env bash
# =============================================================================
# teste.sh — Teste isolado da VNF Policiamento + Escalonamento (passo 13)
#
# Atalho para testes/T14_policer.sh (bateria de testes do passo 8a): ativa a
# firewall (R1), o classificador (R2) e o policer (R3), mede as 3 classes com
# o run.sh, força o vídeo acima do contrato para ver o policer descartar, e
# desativa no fim (também em caso de erro) as VNFs que ativou. Corre num
# terminal da VM, FORA dos nós, com a sessão em Start.
#
# Como se executa:
#   sudo bash /home/core/qsi/vnfs/policer/teste.sh
#   (equivale a: sudo bash /home/core/qsi/testes/correr_todos.sh T14)
#
# Resultados: experiments/testes/<AAAAMMDD_HHMMSS>/T14.txt e T14/.
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../testes" && pwd)/T14_policer.sh" "$@"
