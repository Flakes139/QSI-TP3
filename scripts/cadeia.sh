#!/usr/bin/env bash
# =============================================================================
# cadeia.sh — Liga / desliga a cadeia de VNFs R1 -> R2 -> R3 -> R4 (passo 15)
#
# Corre num terminal da VM, FORA dos nós, com a sessão CORE em Start (~40 s,
# OSPF). Chama os scripts de cada VNF em modo VM (vcmd):
#   R1-Firewall    vnfs/firewall/firewall.sh   (passo 11)
#   R2-Classifier  vnfs/classifier/classifier.sh (passo 12)
#   R3-Policer     vnfs/policer/policer.sh      (passo 13)
#   R4-Monitor     vnfs/monitor/monitor.sh      (passo 14; arranca também o
#                  proxy das métricas na VM, porta 9101)
#
#   ativar     por ordem R1, R2, R3, R4 (cada script é idempotente); pára no
#              primeiro que falhar e desativa os que já tinha ativado
#   desativar  pela ordem inversa R4, R3, R2, R1; continua mesmo que um falhe
#   estado     estado de cada VNF (com contadores); resumo no fim
#
# Como se executa:
#   sudo bash /home/core/qsi/scripts/cadeia.sh ativar
#   sudo bash /home/core/qsi/scripts/cadeia.sh ativar --motor scapy   # motor do classificador
#   sudo bash /home/core/qsi/scripts/cadeia.sh ativar --sem-monitor   # só R1 -> R2 -> R3
#   sudo bash /home/core/qsi/scripts/cadeia.sh estado
#   sudo bash /home/core/qsi/scripts/cadeia.sh desativar
#
# Opções:
#   --sessao DIR     sessão CORE (omissão: o /tmp/pycore.* mais recente)
#   --motor M        motor do classificador do R2: bytes (omissão) ou scapy
#   --sem-monitor    deixa o monitor do R4 de fora (cadeia R1 -> R2 -> R3)
#   -h | --help      esta ajuda
#
# Código de saída: 0 sucesso (estado: as 4 ativas), 1 alguma falhou (estado:
# alguma inativa ou incompleta), 2 erro de utilização ou de ambiente.
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# ------------------------------- Parâmetros ---------------------------------
# ordem da cadeia: nome | script
VNFS=("firewall|$REPO_ROOT/vnfs/firewall/firewall.sh"
      "classificador|$REPO_ROOT/vnfs/classifier/classifier.sh"
      "policer|$REPO_ROOT/vnfs/policer/policer.sh"
      "monitor|$REPO_ROOT/vnfs/monitor/monitor.sh")
MOTOR="bytes"
# ----------------------------------------------------------------------------

ACAO=""; SESS_ARGS=()
usage() { awk 'NR>2 && /^# =+$/ {exit} NR>2 {sub(/^# ?/, ""); print}' "$0"; }
while [ $# -gt 0 ]; do
  case "$1" in
    ativar|desativar|estado) ACAO="$1"; shift ;;
    --sessao) SESS_ARGS=(--sessao "${2:?falta o diretório da sessão}"); shift 2 ;;
    --motor)  MOTOR="${2:?falta o motor}"; shift 2 ;;
    --sem-monitor) unset 'VNFS[3]'; VNFS=("${VNFS[@]}"); shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Opção desconhecida: $1 (ver --help)" >&2; exit 2 ;;
  esac
done
[ -n "$ACAO" ] || { echo "Falta a ação: ativar | desativar | estado" >&2; exit 2; }
[ "$EUID" -eq 0 ] || { echo "É preciso root: sudo bash $0 $ACAO" >&2; exit 2; }
for v in "${VNFS[@]}"; do [ -f "${v#*|}" ] || { echo "Em falta: ${v#*|}" >&2; exit 2; }; done

correr() {   # correr NOME SCRIPT AÇÃO -> código do script
  local nome="$1" s="$2" a="$3" extra=()
  [ "$nome" = classificador ] && [ "$a" = ativar ] && extra=(--motor "$MOTOR")
  bash "$s" "$a" "${extra[@]+"${extra[@]}"}" "${SESS_ARGS[@]+"${SESS_ARGS[@]}"}" </dev/null
}

case "$ACAO" in
  ativar)
    FEITAS=()
    for v in "${VNFS[@]}"; do
      nome="${v%%|*}"; s="${v#*|}"
      echo "== $nome: ativar"
      rc=0; correr "$nome" "$s" ativar 2>&1 | sed 's/^/   /' || rc=${PIPESTATUS[0]}
      if [ "$rc" -ne 0 ]; then
        echo "[FALHA] $nome não ativou (código $rc): a desativar as anteriores" >&2
        for ((i = ${#FEITAS[@]} - 1; i >= 0; i--)); do
          correr "${FEITAS[$i]%%|*}" "${FEITAS[$i]#*|}" desativar >/dev/null 2>&1 || true
        done
        exit 1
      fi
      FEITAS+=("$v")
    done
    NOMES=(); for v in "${VNFS[@]}"; do NOMES+=("${v%%|*}"); done
    echo "[OK] cadeia ativa: $(printf '%s -> ' "${NOMES[@]}" | sed 's/ -> $//')"
    ;;
  desativar)
    N=0
    for ((i = ${#VNFS[@]} - 1; i >= 0; i--)); do
      nome="${VNFS[$i]%%|*}"; s="${VNFS[$i]#*|}"
      echo "== $nome: desativar"
      rc=0; correr "$nome" "$s" desativar 2>&1 | sed 's/^/   /' || rc=${PIPESTATUS[0]}
      [ "$rc" -eq 0 ] || { echo "[FALHA] $nome (código $rc)" >&2; N=$((N + 1)); }
    done
    [ "$N" -eq 0 ] || exit 1
    echo "[OK] cadeia desativada"
    ;;
  estado)
    RES=(); N=0
    for v in "${VNFS[@]}"; do
      nome="${v%%|*}"; s="${v#*|}"
      echo "################ $nome"
      rc=0; correr "$nome" "$s" estado || rc=$?
      case "$rc" in 0) RES+=("$nome: ativa") ;; 3) RES+=("$nome: inativa"); N=$((N + 1)) ;;
                    *) RES+=("$nome: incompleta ou erro (código $rc)"); N=$((N + 1)) ;; esac
    done
    echo; echo "== Resumo da cadeia"
    printf '   %s\n' "${RES[@]}"
    [ "$N" -eq 0 ] || exit 1
    ;;
esac
