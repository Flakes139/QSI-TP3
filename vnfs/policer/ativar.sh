#!/usr/bin/env bash
# =============================================================================
# ativar.sh — Atalho para `policer.sh ativar` (VNF Policiamento + Escalonamento no R3, passo 13)
#
# A estrutura tc, os parâmetros e as opções estão no policer.sh (mesma pasta).
# Corre num terminal da VM, FORA dos nós (modo VM, via vcmd no R3-Policer),
# ou no terminal do nó R3-Policer com --local.
#
# Como se executa:
#   sudo bash /home/core/qsi/vnfs/policer/ativar.sh                # modo VM (vcmd)
#   bash /home/core/qsi/vnfs/policer/ativar.sh --local            # no terminal do R3-Policer
#
# Opções: as do policer.sh (--local, --sessao DIR, --police TAXA, --burst TAM, --be-fila Q).
# Código de saída: o do policer.sh.
# =============================================================================
set -euo pipefail
exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/policer.sh" ativar "$@"
