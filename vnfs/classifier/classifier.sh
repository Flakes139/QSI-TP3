#!/usr/bin/env bash
# =============================================================================
# classifier.sh — Liga/desliga a VNF Classificação no R2-Classifier (passo 12)
#
# ativar:    arranca o classifier.py dentro do R2 e acrescenta UMA regra na
#            tabela mangle que lhe entrega os pacotes vindos do R1:
#              iptables -t mangle -I FORWARD 1 -i eth0 -j NFQUEUE --queue-num 0 --queue-bypass
#            --queue-bypass: se o Python parar, os pacotes passam sem marca
#            (a rede não pára; perde-se só a diferenciação).
# desativar: tira a regra e pára o classifier.py.
# estado:    regra (com contadores), fila NFQUEUE e estatísticas do Python.
#            Código 0 ativa, 3 inativa, 1 incompleta (regra sem processo ou o contrário).
#
# Como se executa (terminal da VM, FORA dos nós, com a sessão em Start):
#   sudo bash /home/core/qsi/vnfs/classifier/classifier.sh ativar [--motor scapy]
#   sudo bash /home/core/qsi/vnfs/classifier/classifier.sh estado
#   sudo bash /home/core/qsi/vnfs/classifier/classifier.sh desativar
# Opções: --motor bytes|scapy (omissão bytes), --sessao DIR (omissão: a
#   sessão CORE mais recente), --local (no terminal do próprio R2).
# Código de saída: 0 sucesso, 1 não ficou como esperado, 2 erro de ambiente.
# =============================================================================
set -euo pipefail

NODE="R2-Classifier"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY="$DIR/classifier.py"
EST="/tmp/qsi-cls/$NODE"                        # .json (estatísticas), .pid, .log
REGRA=(-i eth0 -m comment --comment cls-nfqueue -j NFQUEUE --queue-num 0 --queue-bypass)

ACAO=""; MOTOR="bytes"; MODO="vm"; SESS=""
while [ $# -gt 0 ]; do
  case "$1" in
    ativar|desativar|estado) ACAO="$1"; shift ;;
    --motor)  MOTOR="${2:?falta o motor}"; shift 2 ;;
    --sessao) SESS="${2:?falta o diretório}"; shift 2 ;;
    --local)  MODO="local"; shift ;;
    -h|--help) sed -n '3,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Opção desconhecida: $1 (ver --help)" >&2; exit 2 ;;
  esac
done
[ -n "$ACAO" ] || { echo "Falta a ação: ativar | desativar | estado" >&2; exit 2; }
case "$MOTOR" in bytes|scapy) ;; *) echo "--motor tem de ser bytes ou scapy" >&2; exit 2 ;; esac
[ "$EUID" -eq 0 ] || { echo "É preciso root: sudo bash $0 ..." >&2; exit 2; }

if [ "$MODO" = "vm" ]; then
  [ -n "$SESS" ] || SESS=$(ls -d /tmp/pycore.* 2>/dev/null | sort -t. -k2 -n | tail -1 || true)
  [ -S "$SESS/$NODE" ] || { echo "Nó $NODE não encontrado (sessão CORE em Start? --sessao)" >&2; exit 2; }
  no() { vcmd -c "$SESS/$NODE" -- "$@" </dev/null; }
else
  [ "$(hostname)" = "$NODE" ] || { echo "Este nó não é o $NODE" >&2; exit 2; }
  no() { "$@" </dev/null; }
fi

tem_regra()   { no iptables -w -t mangle -C FORWARD "${REGRA[@]}" 2>/dev/null; }
pid()         { no cat "$EST.pid" 2>/dev/null || true; }
a_correr()    { local p; p="$(pid)"; [ -n "$p" ] && no kill -0 "$p" 2>/dev/null; }
tirar_regra() { while no iptables -w -t mangle -D FORWARD "${REGRA[@]}" 2>/dev/null; do :; done; }
parar_py() {
  local p i; p="$(pid)"
  [ -n "$p" ] || return 0
  no kill "$p" 2>/dev/null || true
  for i in $(seq 1 15); do a_correr || break; sleep 0.2; done
  a_correr && no kill -9 "$p" 2>/dev/null || true
  no rm -f "$EST.pid"
}

case "$ACAO" in
  ativar)
    no python3 -c 'import netfilterqueue' 2>/dev/null || {
      echo "[FALHA] falta a NetfilterQueue na VM (ver README: sudo pip3 install NetfilterQueue)" >&2; exit 2; }
    # recomeçar do zero: sem regra enquanto se troca o processo
    tirar_regra; parar_py
    no mkdir -p /tmp/qsi-cls
    no rm -f "$EST.json"
    no sh -c "setsid python3 '$PY' --motor $MOTOR >'$EST.log' 2>&1 </dev/null &"
    for i in $(seq 1 40); do                       # até 8 s à espera de "a correr"
      no grep -q '"a correr"' "$EST.json" 2>/dev/null && break
      sleep 0.2
    done
    if ! no grep -q '"a correr"' "$EST.json" 2>/dev/null; then
      echo "[FALHA] o classifier.py não arrancou. Log:" >&2
      no tail -n 15 "$EST.log" >&2 || true
      parar_py; exit 1
    fi
    no iptables -w -t mangle -I FORWARD 1 "${REGRA[@]}"
    echo "[OK] classificador ativo no $NODE (motor $MOTOR, PID $(pid)); estatísticas em $EST.json"
    ;;

  desativar)
    tirar_regra; parar_py
    if tem_regra || a_correr; then echo "[FALHA] não ficou desativado" >&2; exit 1; fi
    echo "[OK] classificador desativado no $NODE"
    ;;

  estado)
    echo "Regra (iptables -t mangle -L FORWARD -v -n):"
    no iptables -w -t mangle -L FORWARD -v -n -x | sed 's/^/  /'
    echo "Fila NFQUEUE (fila, portid, em espera, modo, alcance, descartados, ...):"
    no cat /proc/net/netfilter/nfnetlink_queue 2>/dev/null | sed 's/^/  /' || true
    echo "Estatísticas ($EST.json):"
    no cat "$EST.json" 2>/dev/null | sed 's/^/  /' || echo "  (nenhuma)"
    if tem_regra && a_correr; then echo "ESTADO: ativa"; exit 0; fi
    if ! tem_regra && ! a_correr; then echo "ESTADO: inativa"; exit 3; fi
    echo "ESTADO: incompleta (correr ativar ou desativar)"; exit 1
    ;;
esac
