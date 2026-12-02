#!/usr/bin/env bash
# =============================================================================
# desativar.sh — Desativa a VNF Controlo de Acesso no R1-Firewall (passo 11)
#
# Atalho para `firewall.sh desativar` (mesma pasta): as regras, os parâmetros e as
# opções estão no firewall.sh. Corre num terminal da VM, FORA dos nós (modo
# VM, via vcmd no R1-Firewall), ou no terminal do nó R1-Firewall com --local.
#
# Como se executa:
#   sudo bash /home/core/qsi/vnfs/firewall/desativar.sh                # modo VM (vcmd)
#   sudo bash /home/core/qsi/vnfs/firewall/desativar.sh --sessao /tmp/pycore.1
#   bash /home/core/qsi/vnfs/firewall/desativar.sh --local           # no terminal do R1-Firewall
#
# Opções: as do firewall.sh (--local, --sessao DIR, --anti-spoofing, --log-host).
# Código de saída: o do firewall.sh.
# =============================================================================
set -euo pipefail
exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/firewall.sh" desativar "$@"
