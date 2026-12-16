#!/usr/bin/env bash
# =============================================================================
# estado.sh — Atalho para `monitor.sh estado` (VNF Monitorização no R4, passo 14)
#
# As regras, os parâmetros e as opções estão no monitor.sh (mesma pasta).
# Corre num terminal da VM, FORA dos nós (modo VM, via vcmd no R4-Monitor),
# ou no terminal do nó R4-Monitor com --local.
#
# Como se executa:
#   sudo bash /home/core/qsi/vnfs/monitor/estado.sh                # modo VM (vcmd)
#   bash /home/core/qsi/vnfs/monitor/estado.sh --local            # no terminal do R4-Monitor
#
# Opções: as do monitor.sh (--local, --sessao DIR, --sem-proxy).
# Código de saída: o do monitor.sh.
# =============================================================================
set -euo pipefail
exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/monitor.sh" estado "$@"
