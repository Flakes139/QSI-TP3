#!/usr/bin/env bash
# =============================================================================
# intruso.sh — Tentativas de acesso não autorizado ao Servidor, passo 5
#
# Corre no nó **PC-Intruso** (10.0.1.13). Serve para o teste da firewall do
# R1 (passo 11): tenta usar serviços do Servidor e mostra, para cada um, se a
# tentativa passou ou não.
#
#   TCP (ligação com /dev/tcp do bash, com timeout):
#     22/tcp (SSH), 80/tcp (HTTP), 5201/tcp, 5202/tcp, 5203/tcp (iperf3)
#       aceite      -> ligação estabelecida (o serviço existe e a rede deixou passar)
#       recusada    -> RST do Servidor (a rede deixou passar, mas não há serviço)
#       sem resposta-> timeout: o pacote foi descartado pelo caminho (firewall)
#   UDP 5201/udp, 5202/udp: rajada curta de datagramas (UDP não tem resposta;
#       a prova de bloqueio está nos contadores/LOG do R1: vnfs/firewall/estado.sh)
#   ICMP: ping ao Servidor
#
# Por omissão as tentativas TCP às portas do iperf3 só abrem e fecham a
# ligação (não ocupam o servidor iperf3 durante um teste legítimo: se estiver
# ocupado, o iperf3 recusa e o teste em curso não é afetado). `--iperf` faz
# também testes iperf3 curtos (usar só com os servidores livres).
#
# Sem firewall (antes do passo 11) o esperado é tudo passar (portas sem
# serviço dão "recusada"). Com a firewall, tudo bloqueado ("sem resposta").
# Correr também num PC legítimo com `--portas 22,80 --sem-udp --sem-ping
# --firewall` mostra que os serviços não autorizados estão fechados para eles
# (o ping e as portas 5201-5203 são autorizados para os PCs legítimos, por
# isso ficam de fora nesse caso).
#
# Como se executa:
#   a) Pelo lançador: `sudo bash /home/core/qsi/traffic/run.sh --intruso`.
#   b) No terminal do nó PC-Intruso no CORE (caminho absoluto):
#          bash /home/core/qsi/traffic/intruso.sh
#          bash /home/core/qsi/traffic/intruso.sh --firewall      # espera tudo bloqueado
#          bash /home/core/qsi/traffic/intruso.sh --iperf
#          bash /home/core/qsi/traffic/intruso.sh --portas 22,80 --sem-udp --sem-ping --firewall   # PC legítimo
#   c) Num terminal da VM fora dos nós:
#          sudo vcmd -c /tmp/pycore.<N>/PC-Intruso -- bash /home/core/qsi/traffic/intruso.sh
#   (Na VM o repositório também está em /media/sf_QSI-TP3; qualquer dos dois.)
#
# Opções:
#   --firewall        modo verificação: cada tentativa que passe conta como
#                     FALHA e o script sai com código 1
#   --iperf           acrescenta testes iperf3 curtos a 5201/udp, 5202/udp e 5203/tcp
#   --portas LISTA    portas TCP a tentar (por omissão: 22,80,5201,5202,5203)
#   --udp LISTA       portas UDP da rajada (por omissão: 5201,5202; '' = nenhuma)
#   --sem-udp         sem rajadas UDP (o mesmo que --udp '')
#   --sem-ping        não faz o ping ao Servidor
#   -s IP             IP do Servidor
#   -h | --help       esta ajuda
#
# Código de saída: 0; com --firewall, 1 se alguma tentativa passar.
# =============================================================================
set -euo pipefail

# ------------------------------- Parâmetros ---------------------------------
SERVER_IP="10.0.2.10"
PC_IP="10.0.1.13"                 # IP esperado deste nó (só para aviso)
TCP_PORTS="22,80,5201,5202,5203"  # 22 SSH e 80 HTTP: não autorizados; 5201-5203: serviços
UDP_PORTS="5201,5202"             # VoIP e Vídeo
TIMEOUT=3                         # segundos por tentativa TCP
UDP_PACOTES=20                    # datagramas por porta UDP
PING_N=3                          # pings ao Servidor
IPERF_T=3                         # duração de cada teste com --iperf (s)
# ----------------------------------------------------------------------------

MODE_FW=0
DO_IPERF=0
DO_PING=1
usage() { awk 'NR>2 && /^# =+$/ {exit} NR>2 {sub(/^# ?/, ""); print}' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --firewall) MODE_FW=1; shift ;;
    --iperf)    DO_IPERF=1; shift ;;
    --portas)   TCP_PORTS="${2:?falta a lista de portas}"; shift 2 ;;
    --udp)      [ $# -ge 2 ] || { echo "falta a lista de portas UDP" >&2; exit 2; }
                UDP_PORTS="$2"; shift 2 ;;
    --sem-udp)  UDP_PORTS=""; shift ;;
    --sem-ping) DO_PING=0; shift ;;
    -s)         SERVER_IP="${2:?falta o IP}"; shift 2 ;;
    -h|--help)  usage; exit 0 ;;
    *) echo "Opção desconhecida: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if ! ip -4 -o addr show 2>/dev/null | grep -q " $PC_IP/"; then
  echo "[AVISO] este nó ($(hostname)) não tem o IP $PC_IP (esperado no PC-Intruso); a correr na mesma." >&2
fi

N_PASS=0; N_BLOCK=0
# passou: a tentativa chegou ao Servidor (FALHA no modo --firewall)
passou()    { N_PASS=$((N_PASS + 1));
              if [ "$MODE_FW" -eq 1 ]; then printf '  [FALHA] %s\n' "$*"; else printf '  [PASSA] %s\n' "$*"; fi; }
bloqueado() { N_BLOCK=$((N_BLOCK + 1));
              if [ "$MODE_FW" -eq 1 ]; then printf '  [OK]    %s\n' "$*"; else printf '  [BLOQ]  %s\n' "$*"; fi; }
info()      { printf '  [INFO]  %s\n' "$*"; }

echo "Intruso: $(hostname) -> $SERVER_IP  ($(date '+%Y-%m-%d %H:%M:%S'))"
[ "$MODE_FW" -eq 1 ] && echo "Modo --firewall: espera-se tudo bloqueado"

echo "--- TCP ---"
IFS=',' read -r -a tports <<<"$TCP_PORTS"
for p in "${tports[@]}"; do
  rc=0
  err=$(timeout "$TIMEOUT" bash -c "exec 3<>/dev/tcp/$SERVER_IP/$p" 2>&1) || rc=$?
  if [ "$rc" -eq 0 ]; then
    passou "$p/tcp: ligação aceite"
  elif [ "$rc" -eq 124 ]; then
    bloqueado "$p/tcp: sem resposta em ${TIMEOUT}s (descartado no caminho)"
  elif grep -qi 'refused' <<<"$err"; then
    passou "$p/tcp: recusada pelo Servidor (RST: chegou lá, mas não há serviço)"
  else
    # ex.: "No route to host" (ICMP de rejeição de uma regra REJECT)
    bloqueado "$p/tcp: rejeitada no caminho ($(tail -1 <<<"$err" | sed -E 's/.*: //'))"
  fi
done

echo "--- UDP ---"
uports=()
[ -n "$UDP_PORTS" ] && IFS=',' read -r -a uports <<<"$UDP_PORTS"
[ "${#uports[@]}" -gt 0 ] || info "sem rajadas UDP (--sem-udp)"
for p in "${uports[@]+"${uports[@]}"}"; do
  sent=0
  for _ in $(seq "$UDP_PACOTES"); do
    if (echo "intruso $(date +%s.%N)" >"/dev/udp/$SERVER_IP/$p") 2>/dev/null; then sent=$((sent + 1)); fi
  done
  info "$p/udp: $sent datagramas enviados (UDP sem resposta; confirmar nos contadores do R1: vnfs/firewall/estado.sh)"
done

echo "--- ICMP ---"
if [ "$DO_PING" -eq 0 ]; then
  info "ping ignorado (--sem-ping)"
elif out=$(ping -c "$PING_N" -W 1 "$SERVER_IP" 2>&1); then
  passou "ping $SERVER_IP: $(grep -Eo '[0-9]+% packet loss' <<<"$out" || echo 'com resposta')"
else
  bloqueado "ping $SERVER_IP: sem resposta ($(grep -Eo '[0-9]+% packet loss' <<<"$out" || echo 'falhou'))"
fi

if [ "$DO_IPERF" -eq 1 ]; then
  echo "--- iperf3 (${IPERF_T}s cada) ---"
  if ! command -v iperf3 >/dev/null 2>&1; then
    info "iperf3 não instalado; testes iperf3 ignorados"
  else
    for spec in "5201 -u -b 100K -l 160" "5202 -u -b 5M -l 1200" "5203"; do
      read -r p extra <<<"$spec"
      # shellcheck disable=SC2086
      if out=$(timeout $((IPERF_T + TIMEOUT + 2)) iperf3 -c "$SERVER_IP" -p "$p" -t "$IPERF_T" $extra 2>&1); then
        passou "iperf3 $p ($([ -n "$extra" ] && echo udp || echo tcp)): $(grep -E 'receiver' <<<"$out" | tail -1 | sed -E 's/ +/ /g')"
      elif grep -qi 'busy' <<<"$out"; then
        passou "iperf3 $p: servidor ocupado com outro teste (chegou ao Servidor; repetir com os servidores livres)"
      else
        bloqueado "iperf3 $p: falhou ($(tail -1 <<<"$out"))"
      fi
    done
  fi
fi

echo "=== Resumo: $N_PASS tentativa(s) passaram, $N_BLOCK bloqueada(s) ==="
if [ "$MODE_FW" -eq 1 ] && [ "$N_PASS" -gt 0 ]; then exit 1; fi
exit 0
