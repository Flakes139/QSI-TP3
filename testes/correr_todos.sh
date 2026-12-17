#!/usr/bin/env bash
# =============================================================================
# correr_todos.sh — Corre a bateria de testes no CORE e faz o resumo (passo 8a)
#
# Corre na VM, FORA dos nós, com a sessão CORE em Start há ~40 s (OSPF).
# Corre os testes testes/TXX_*.sh por ordem (ou só os indicados), continua
# mesmo que um falhe, e no fim mostra e grava uma tabela PASSOU / FALHOU /
# ERRO DE AMBIENTE por teste em experiments/testes/<AAAAMMDD_HHMMSS>/RESUMO.txt.
# O output de cada teste fica em experiments/testes/<data>/TXX.txt e os dados
# em experiments/testes/<data>/TXX/. Os testes das VNFs (T12: firewall do R1,
# passo 11; T13: classificador do R2, passo 12; T14: policer do R3 com a
# cadeia R1+R2+R3, passo 13; T15: monitor do R4 e cadeia completa, passos 14
# e 15; T16: Prometheus + Grafana, passo 14b) ativam as VNFs e desativam-nas no fim (trap); como correm depois dos
# T01-T11, esses correm sempre sem VNFs.
#
# Como se executa (o repositório pode estar em /home/core/qsi ou em
# /media/sf_QSI-TP3; os caminhos são resolvidos pela localização do script):
#   sudo bash /home/core/qsi/testes/correr_todos.sh             # todos, T01-T16 (~16 min)
#   sudo bash /home/core/qsi/testes/correr_todos.sh T12         # só a firewall (passo 11)
#   sudo bash /home/core/qsi/testes/correr_todos.sh T13         # só o classificador (passo 12)
#   sudo bash /home/core/qsi/testes/correr_todos.sh T14         # só o policer + cadeia (passo 13)
#   sudo bash /home/core/qsi/testes/correr_todos.sh T15         # só o monitor + cadeia completa (passos 14-15)
#   sudo bash /home/core/qsi/testes/correr_todos.sh T02 T05     # só alguns
#   sudo bash /home/core/qsi/testes/correr_todos.sh --listar    # lista os testes
#   sudo QSI_SESSAO=/tmp/pycore.1 bash /home/core/qsi/testes/correr_todos.sh
#
# Opções:
#   TXX ...      IDs dos testes a correr (por omissão, todos)
#   --pausa SEG  pausa entre testes (omissão: PAUSA), para a fila do tbf esvaziar
#   --listar     mostra os testes disponíveis e sai
#   -h | --help  esta ajuda
#
# Código de saída: 0 se todos passaram, 1 se algum falhou, 2 se nenhum falhou
# mas algum deu erro de ambiente (ou em erro de utilização).
# =============================================================================
set -euo pipefail

# ------------------------------- Parâmetros ---------------------------------
PAUSA=3                           # s entre testes
# ----------------------------------------------------------------------------

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$DIR/.." && pwd)"
usage() { awk 'NR>2 && /^# =+$/ {exit} NR>2 {sub(/^# ?/, ""); print}' "$0"; }

mapfile -t TODOS < <(cd "$DIR" && ls T[0-9][0-9]_*.sh 2>/dev/null | sort)
[ "${#TODOS[@]}" -gt 0 ] || { echo "Nenhum teste em $DIR" >&2; exit 2; }

PEDIDOS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --pausa)  PAUSA="${2:?falta a pausa}"; shift 2 ;;
    --listar)
      for f in "${TODOS[@]}"; do
        printf '%-26s %s\n' "$f" "$(sed -n '3s/^# [^ ]* — //p' "$DIR/$f")"
      done
      exit 0 ;;
    -h|--help) usage; exit 0 ;;
    T[0-9][0-9]*) PEDIDOS+=("${1%%_*}"); shift ;;
    *) echo "Argumento desconhecido: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[ "$EUID" -eq 0 ] || { echo "É preciso root (os testes usam vcmd): sudo bash $0" >&2; exit 2; }

SEL=()
if [ "${#PEDIDOS[@]}" -eq 0 ]; then
  SEL=("${TODOS[@]}")
else
  for p in "${PEDIDOS[@]}"; do
    f="$(printf '%s\n' "${TODOS[@]}" | grep -E "^${p}_" | head -1 || true)"
    [ -n "$f" ] || { echo "Teste desconhecido: $p (ver --listar)" >&2; exit 2; }
    SEL+=("$f")
  done
fi

STAMP="$(date +%Y%m%d_%H%M%S)"
export QSI_TESTES_DIR="$REPO_ROOT/experiments/testes/$STAMP"
mkdir -p "$QSI_TESTES_DIR"
RESUMO="$QSI_TESTES_DIR/RESUMO.txt"
INICIO=$(date +%s)

echo "Bateria de testes — $(date '+%Y-%m-%d %H:%M:%S')"
echo "Resultados: $QSI_TESTES_DIR"
echo "Testes: ${SEL[*]}"

declare -A RES=() DUR=() LINHA=()
for i in "${!SEL[@]}"; do
  f="${SEL[$i]}"; id="${f%%_*}"
  echo; echo "################ $f ################"
  t0=$(date +%s); rc=0
  bash "$DIR/$f" </dev/null || rc=$?
  DUR[$id]=$(( $(date +%s) - t0 ))
  case "$rc" in
    0) RES[$id]="PASSOU" ;;
    2) RES[$id]="ERRO DE AMBIENTE" ;;
    130) RES[$id]="INTERROMPIDO" ;;
    *) RES[$id]="FALHOU" ;;
  esac
  LINHA[$id]="$(cat "$QSI_TESTES_DIR/.$id.resultado" 2>/dev/null || echo "RESULTADO $id: sem linha de resultado (código $rc)")"
  rm -f "$QSI_TESTES_DIR/.$id.resultado"
  [ "$rc" -eq 130 ] && { echo "Interrompido pelo utilizador."; break; }
  if [ "$i" -lt $(( ${#SEL[@]} - 1 )) ] && [ "$PAUSA" -gt 0 ]; then sleep "$PAUSA"; fi
done

N_P=0; N_F=0; N_A=0
{
  echo "===== Resumo da bateria de testes ($STAMP) ====="
  echo "Repositório: $REPO_ROOT (commit $(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo '?'))"
  echo "Sessão:      ${QSI_SESSAO:-$(ls -d /tmp/pycore.* 2>/dev/null | sort -t. -k2 -n | tail -1 || echo '?')}"
  echo "Duração:     $(( $(date +%s) - INICIO )) s"
  echo
  printf '%-24s %-18s %6s\n' "Teste" "Resultado" "Tempo"
  printf '%-24s %-18s %6s\n' "------------------------" "------------------" "------"
  for f in "${SEL[@]}"; do
    id="${f%%_*}"
    [ -n "${RES[$id]:-}" ] || continue
    printf '%-24s %-18s %5ss\n' "${f%.sh}" "${RES[$id]}" "${DUR[$id]}"
  done
  echo
  for f in "${SEL[@]}"; do
    id="${f%%_*}"
    [ -n "${RES[$id]:-}" ] && echo "${LINHA[$id]}"
  done
} >"$RESUMO"
for id in "${!RES[@]}"; do
  case "${RES[$id]}" in PASSOU) N_P=$((N_P+1)) ;; "ERRO DE AMBIENTE") N_A=$((N_A+1)) ;; *) N_F=$((N_F+1)) ;; esac
done
echo "Total: $N_P passaram, $N_F falharam, $N_A com erro de ambiente" >>"$RESUMO"

echo; cat "$RESUMO"
echo "Resumo gravado em $RESUMO"

if [ -n "${SUDO_USER:-}" ]; then
  grp="$(id -gn "$SUDO_USER" 2>/dev/null || echo "$SUDO_USER")"
  chown -R "$SUDO_USER:$grp" "$QSI_TESTES_DIR" 2>/dev/null || true
fi
[ "$N_F" -eq 0 ] || exit 1
[ "$N_A" -eq 0 ] || exit 2
exit 0
