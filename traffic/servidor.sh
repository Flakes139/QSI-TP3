#!/usr/bin/env bash
# =============================================================================
# servidor.sh — Servidores iperf3 e eco das sondas de RTT do Servidor (10.0.2.10), passos 5 e 5a
#
# Corre no nó **Servidor**. Arranca um `iperf3 -s -D` por porta de serviço:
#   5201  VoIP   (o cliente usa UDP; o iperf3 abre também o canal de controlo TCP)
#   5202  Vídeo  (UDP)
#   5203  Bulk   (TCP)
# Um iperf3 servidor só atende um teste de cada vez, por isso cada classe tem
# a sua porta (e a classificação do R2 é feita pela porta de destino).
# Arranca também o eco UDP das sondas de RTT (passo 5a, `traffic/rtt_probe.py
# servidor --daemon`) em 5211/udp (EF), 5212/udp (AF41) e 5213/udp (BE), a não
# ser com --sem-eco.
#
# Idempotente: antes de arrancar, mata as instâncias antigas nestas portas
# (pelo ficheiro de PID e pela linha de comando), por isso pode correr-se
# várias vezes.
#
# Como se executa:
#   a) Pelo lançador (recomendado): `sudo bash /home/core/qsi/traffic/run.sh`
#      corre este script no Servidor via vcmd.
#   b) À mão, num terminal da VM fora dos nós:
#          sudo vcmd -c /tmp/pycore.<N>/Servidor -- bash /home/core/qsi/traffic/servidor.sh
#   c) No terminal do nó Servidor no CORE (caminho absoluto: o terminal do nó
#      não abre na raiz do repositório):
#          bash /home/core/qsi/traffic/servidor.sh            # arrancar
#          bash /home/core/qsi/traffic/servidor.sh --estado   # ver se estão à escuta
#          bash /home/core/qsi/traffic/servidor.sh --parar    # parar todos
#   (Na VM o repositório também está em /media/sf_QSI-TP3; qualquer dos dois.)
#
# Opções:
#   --estado     mostra as portas à escuta e sai
#   --parar      mata os servidores destas portas (iperf3 e eco) e sai
#   --sem-eco    não arranca (nem verifica) o eco das sondas de RTT
#   -h | --help  esta ajuda
#
# Logs dos servidores: $LOG_DIR/iperf3-<porta>.log e /tmp/qsi-rtt/eco.log
# (fora do repositório).
# Código de saída: 0 se todas as portas ficarem à escuta, 1 se alguma falhar,
# 2 em erro de utilização ou de ambiente.
# =============================================================================
set -euo pipefail

# ------------------------------- Parâmetros ---------------------------------
SERVER_IP="10.0.2.10"
PORTS=(5201 5202 5203)            # VoIP, Vídeo, Bulk (Decisões de arquitetura)
LOG_DIR="/tmp/qsi-iperf3"
RTT_PORTS=(5211 5212 5213)        # eco das sondas de RTT: EF, AF41, BE (passo 5a)
# ----------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTT_PROBE="$SCRIPT_DIR/rtt_probe.py"
RTT_PORTS_TXT="$(IFS=,; echo "${RTT_PORTS[*]}")"

ACTION="start"
ECO=1
usage() { awk 'NR>2 && /^# =+$/ {exit} NR>2 {sub(/^# ?/, ""); print}' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --estado)  ACTION="estado"; shift ;;
    --parar)   ACTION="parar"; shift ;;
    --sem-eco) ECO=0; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Opção desconhecida: $1" >&2; usage >&2; exit 2 ;;
  esac
done

command -v iperf3 >/dev/null 2>&1 || { echo "iperf3 não está instalado neste nó." >&2; exit 2; }
if [ "$ECO" -eq 1 ] && ! command -v python3 >/dev/null 2>&1; then
  echo "python3 não está instalado neste nó: o eco das sondas de RTT não arranca (usar --sem-eco)." >&2; exit 2
fi

# Aviso (não fatal) se o nó não tiver o IP do Servidor
if ! ip -4 -o addr show 2>/dev/null | grep -q " $SERVER_IP/"; then
  echo "[AVISO] este nó ($(hostname)) não tem o IP $SERVER_IP; este script é para o nó Servidor." >&2
fi

listening() { ss -ltn "sport = :$1" 2>/dev/null | tail -n +2 | grep -q .; }
listening_udp() { ss -lun "sport = :$1" 2>/dev/null | tail -n +2 | grep -q .; }

stop_eco() {
  python3 "$RTT_PROBE" servidor --parar >/dev/null 2>&1 || true
  # instâncias lançadas à mão, sem pidfile
  pkill -f "rtt_probe\.py servidor" 2>/dev/null || true
}

stop_port() {
  local p="$1" pidf="$LOG_DIR/iperf3-$1.pid"
  if [ -f "$pidf" ]; then
    # o iperf3 -D escreve o PID seguido de um byte nulo: tirá-lo evita o aviso
    # "command substitution: ignored null byte in input" do bash
    kill "$(tr -d '\0' <"$pidf")" 2>/dev/null || true
    rm -f "$pidf"
  fi
  # instâncias lançadas à mão (sem ficheiro de PID)
  pkill -f "iperf3 (.* )?-s( .*)? -p $p( |\$)" 2>/dev/null || true
  pkill -f "iperf3 (.* )?-p $p( .*)? -s( |\$)" 2>/dev/null || true
}

show_state() {
  local p rc=0
  for p in "${PORTS[@]}"; do
    if listening "$p"; then echo "[OK]    iperf3 à escuta em $p/tcp (controlo; dados UDP/TCP na mesma porta)"
    else echo "[FALHA] nada à escuta em $p/tcp"; rc=1; fi
  done
  if [ "$ECO" -eq 1 ]; then
    for p in "${RTT_PORTS[@]}"; do
      if listening_udp "$p"; then echo "[OK]    eco da sonda de RTT à escuta em $p/udp"
      else echo "[FALHA] nada à escuta em $p/udp (eco da sonda de RTT; ver /tmp/qsi-rtt/eco.log)"; rc=1; fi
    done
  fi
  return "$rc"
}

mkdir -p "$LOG_DIR"

case "$ACTION" in
  estado)
    show_state ;;
  parar)
    for p in "${PORTS[@]}"; do stop_port "$p"; done
    stop_eco
    sleep 0.5
    echo "[OK] servidores iperf3 parados nas portas ${PORTS[*]}"
    echo "[OK] eco das sondas de RTT parado (${RTT_PORTS[*]}/udp)" ;;
  start)
    for p in "${PORTS[@]}"; do stop_port "$p"; done
    sleep 0.5
    for p in "${PORTS[@]}"; do
      iperf3 -s -p "$p" -D -I "$LOG_DIR/iperf3-$p.pid" --logfile "$LOG_DIR/iperf3-$p.log"
    done
    if [ "$ECO" -eq 1 ]; then
      stop_eco
      # --daemon fecha stdin/stdout/stderr, por isso o vcmd e o `| tee` do run.sh não ficam presos
      python3 "$RTT_PROBE" servidor --daemon --portas "$RTT_PORTS_TXT" </dev/null || true
    fi
    # dar tempo aos daemons para abrirem o socket
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      all=1
      for p in "${PORTS[@]}"; do listening "$p" || all=0; done
      if [ "$ECO" -eq 1 ]; then
        for p in "${RTT_PORTS[@]}"; do listening_udp "$p" || all=0; done
      fi
      [ "$all" -eq 1 ] && break
      sleep 0.3
    done
    echo "Servidor $(hostname) ($SERVER_IP):"
    show_state ;;
esac
