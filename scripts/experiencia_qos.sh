#!/usr/bin/env bash
# =============================================================================
# experiencia_qos.sh — Experiência com a cadeia de QoS ativa e comparação com a
#                      baseline (passo 18)
#
# Corre num terminal normal da VM, FORA dos nós, com a sessão do CORE em Start
# (~40 s depois do Start, para o OSPF convergir; correr antes o
# scripts/check_connectivity.sh). É um atalho para `baseline.sh --com-qos`:
# a experiência é a mesma da baseline (mesmo código, mesmas cargas, portas,
# sondas, duração e pausas), com a cadeia R1 -> R2 -> R3 -> R4 ativa.
#   1) sessão e tbf do gargalo no R4 (bottleneck.sh, contadores a zero)
#   2) cadeia.sh ativar e cadeia.sh estado (aborta se não ficarem as 4 ativas)
#   3) N repetições x T s do traffic/run.sh --monitor (omissão 3 x 60 s, pausa
#      15 s, como a baseline), com o tbf do R4 e `tc -s` do R3 antes e depois
#      de cada repetição
#   4) cadeia.sh estado no fim e desativação da cadeia (também em erro ou
#      Ctrl-C; --manter para a deixar ativa)
#   5) resumo (scripts/baseline_resumo.py) e comparação com a baseline mais
#      recente do mesmo cenário em experiments/baseline/ (ou --baseline DIR):
#      comparacao/ com os CSV e PNG do analisar.py --comparar e a tabela.md
#      do scripts/comparar_qos.py
# Resultados em experiments/qos/<AAAAMMDD_HHMMSS>[_agressivo][_rapido]/.
#
# Como se executa (o repositório na VM está em /home/core/qsi):
#   sudo bash /home/core/qsi/scripts/experiencia_qos.sh --rapido   # 1 x 20 s, para validar (~1 min)
#   sudo bash /home/core/qsi/scripts/experiencia_qos.sh            # 3 x 60 s (~5 min)
#   sudo bash /home/core/qsi/scripts/experiencia_qos.sh --agressivo   # cenário agressivo (precisa
#                                        # de uma baseline.sh --agressivo para a comparação)
#   sudo bash /home/core/qsi/scripts/experiencia_qos.sh --baseline /home/core/qsi/experiments/baseline/<data>
#   sudo bash /home/core/qsi/scripts/experiencia_qos.sh --manter   # deixa a cadeia ativa no fim
#
# Aceita todas as opções do baseline.sh (-n, -t, -p, --rapido, --agressivo,
# --manter, --baseline DIR, --sem-comparacao, --motor M, --intruso, --sessao,
# --saida, -h). Código de saída: o do baseline.sh.
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
case "${1:-}" in
  -h|--help)
    awk 'NR>2 && /^# =+$/ {exit} NR>2 {sub(/^# ?/, ""); print}' "$0"
    echo "----- opções do baseline.sh -----"
    exec bash "$SCRIPT_DIR/baseline.sh" --help ;;
esac
exec bash "$SCRIPT_DIR/baseline.sh" --com-qos "$@"
