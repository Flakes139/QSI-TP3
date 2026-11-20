#!/usr/bin/env bash
# =============================================================================
# bottleneck.sh — Gargalo de 10 Mbit/s no sentido clientes -> Servidor (passo 4a)
#
# Aplica um `tc tbf` na saída da eth1 do R4-Monitor (lado do SW2/Servidor).
#
# Porquê: no CORE 7.5.2 o `bandwidth` do link l9 só fica na veth do lado do
# host (par da eth1 do R4), que limita o tráfego Servidor -> clientes. O teste
# do passo 4a mostrou o sentido clientes -> Servidor sem limite (~655 Mbit/s),
# e é nesse sentido que vai o tráfego de QoS (PCs -> Servidor). Este script
# fecha esse sentido com um tbf. O limite do CORE no l9 fica como está.
#
# Parâmetros do tbf:
#   RATE=10mbit    capacidade do gargalo.
#   BURST=15k      balde de tokens (~10 pacotes de 1500 B): rajadas curtas sem
#                  ultrapassar a taxa média.
#   LATENCY=100ms  tamanho da fila = tempo máximo que um pacote pode esperar no
#                  tbf (~ RATE*LATENCY + BURST = 125 kB + 15 kB, ~93 pacotes de
#                  1500 B). Na baseline (sem QoS) a fila tem de ser grande o
#                  bastante para o bulk TCP a encher e a latência do VoIP
#                  piorar de forma visível: os slides do professor mostram
#                  ~80 ms sem QoS; com 100 ms o atraso de fila pode chegar a
#                  esse valor. Uma fila curta (ex.: 10 ms) esconderia o problema
#                  que a QoS resolve.
#
# Sem conflito com o shaper do R3 (passo 13, `tc htb` a ~9,5 Mbit/s na eth1 do
# R3): são nós e interfaces diferentes. Com o shaper ativo a fila forma-se no
# R3 (abaixo dos 10 Mbit/s) e este tbf fica praticamente vazio.
#
# Não persiste: a qdisc desaparece com o Stop da sessão (o namespace do nó é
# destruído). Correr de novo depois de cada Start (e depois do OSPF convergir).
#
# Onde corre / como se executa (dois modos):
#
#   a) Modo VM (recomendado) — num terminal normal da VM, FORA dos nós, com a
#      sessão do CORE em Start. Usa `vcmd` para correr o `tc` no R4-Monitor:
#          sudo bash /home/core/qsi/scripts/bottleneck.sh           # aplicar
#          sudo bash /home/core/qsi/scripts/bottleneck.sh --show    # ver estado
#          sudo bash /home/core/qsi/scripts/bottleneck.sh --off     # remover
#          sudo bash /home/core/qsi/scripts/bottleneck.sh --sessao /tmp/pycore.1
#
#   b) Modo nó — dentro do terminal do nó R4-Monitor no CORE (o terminal do nó
#      não abre na raiz do repositório, por isso usar o caminho absoluto):
#          bash /home/core/qsi/scripts/bottleneck.sh --local [--off|--show]
#      Recusa correr noutro nó (evita pôr o tbf, por engano, na eth1 do R3,
#      onde fica o shaper do passo 13).
#
# Opções:
#   --local           modo nó (corre o tc diretamente, no nó atual)
#   --sessao DIR      diretório da sessão CORE (por omissão: o /tmp/pycore.* mais recente)
#   --off             remove o tbf (sem erro se não existir)
#   --show            mostra `tc -s qdisc show dev eth1` no R4-Monitor
#   -h | --help       esta ajuda
#
# Idempotente: aplicar usa `tc qdisc replace`, por isso pode correr-se várias
# vezes; `--off` só apaga a raiz se ela for um tbf.
#
# Código de saída: 0 em sucesso, 1 se o tbf não ficar como esperado, 2 em
# erro de utilização ou de ambiente.
# =============================================================================
set -euo pipefail

# ------------------------------- Parâmetros ---------------------------------
NODE="R4-Monitor"
IFACE="eth1"
RATE="10mbit"
BURST="15k"
LATENCY="100ms"
# Como o `tc` mostra a taxa depois de aplicada (10mbit -> "rate 10Mbit")
RATE_RE='rate (10Mbit|10000Kbit|10000000bit)([^0-9]|$)'
# ----------------------------------------------------------------------------

MODE="vm"
ACTION="apply"
SESS=""

# Ajuda = bloco de comentário do cabeçalho (entre as duas linhas de '=')
usage() { awk 'NR>2 && /^# =+$/ {exit} NR>2 {sub(/^# ?/, ""); print}' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --local)   MODE="local"; shift ;;
    --sessao)  SESS="${2:?falta o diretório da sessão}"; shift 2 ;;
    --off)     ACTION="off"; shift ;;
    --show)    ACTION="show"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Opção desconhecida: $1" >&2; usage >&2; exit 2 ;;
  esac
done

# Executa um comando no R4-Monitor (via vcmd no modo VM, diretamente no modo nó)
run_on_node() {
  if [ "$MODE" = "vm" ]; then
    vcmd -c "$SESS/$NODE" -- "$@"
  else
    "$@"
  fi
}

# ------------------------------ Preparação ----------------------------------
if [ "$EUID" -ne 0 ]; then
  echo "É preciso root para alterar qdiscs: sudo bash $0 (no terminal do nó já se é root)" >&2
  exit 2
fi

if [ "$MODE" = "vm" ]; then
  if ! command -v vcmd >/dev/null 2>&1; then
    echo "vcmd não encontrado. Corra no terminal do $NODE com --local." >&2; exit 2
  fi
  if [ -z "$SESS" ]; then
    SESS=$(ls -d /tmp/pycore.* 2>/dev/null | sort -t. -k2 -n | tail -1 || true)
  fi
  if [ -z "$SESS" ] || [ ! -d "$SESS" ]; then
    echo "Nenhuma sessão CORE ativa encontrada (carregue em Start ou use --sessao)." >&2; exit 2
  fi
  if [ ! -S "$SESS/$NODE" ]; then
    echo "Nó $NODE não encontrado na sessão ($SESS/$NODE)." >&2; exit 2
  fi
  echo "Modo VM — sessão: $SESS — nó: $NODE $IFACE"
else
  if [ "$(hostname)" != "$NODE" ]; then
    echo "Este nó é '$(hostname)', não $NODE. Abra o terminal do $NODE ou use o modo VM." >&2
    exit 2
  fi
  echo "Modo nó — nó: $NODE $IFACE"
fi

if ! run_on_node ip link show dev "$IFACE" >/dev/null 2>&1; then
  echo "Interface $IFACE não existe em $NODE." >&2; exit 2
fi

# qdiscs da interface (sem o filtro `root` do tc, que versões antigas não têm)
qdiscs() { run_on_node tc qdisc show dev "$IFACE" 2>/dev/null || true; }
TBF_ROOT_RE='^qdisc tbf [0-9a-f]*: root'
has_tbf_root() { grep -Eq "$TBF_ROOT_RE" <<<"$1"; }

# -------------------------------- Ações -------------------------------------
case "$ACTION" in
  apply)
    run_on_node tc qdisc replace dev "$IFACE" root tbf \
      rate "$RATE" burst "$BURST" latency "$LATENCY"
    out=$(qdiscs)
    echo "tc qdisc show dev $IFACE ($NODE):"
    sed 's/^/  /' <<<"${out:-(vazio)}"
    if has_tbf_root "$out" && grep -E "$TBF_ROOT_RE" <<<"$out" | grep -Eq "$RATE_RE"; then
      echo "[OK] tbf $RATE (burst $BURST, latency $LATENCY) na saída de $NODE $IFACE (sentido clientes -> Servidor)"
    else
      echo "[FALHA] o tbf não ficou como esperado em $NODE $IFACE" >&2
      exit 1
    fi
    ;;
  off)
    if has_tbf_root "$(qdiscs)"; then
      run_on_node tc qdisc del dev "$IFACE" root 2>/dev/null || true
      echo "[OK] tbf removido de $NODE $IFACE"
    else
      echo "[OK] não havia tbf em $NODE $IFACE (nada a remover)"
    fi
    echo "tc qdisc show dev $IFACE ($NODE):"
    out=$(qdiscs)
    sed 's/^/  /' <<<"${out:-(vazio)}"
    ;;
  show)
    echo "tc -s qdisc show dev $IFACE ($NODE):"
    run_on_node tc -s qdisc show dev "$IFACE" | sed 's/^/  /'
    ;;
esac
