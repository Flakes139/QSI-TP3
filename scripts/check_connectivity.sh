#!/usr/bin/env bash
# =============================================================================
# check_connectivity.sh — Verificação de conectividade da topologia TP3 (passo 4)
#
# Verifica, nó a nó:
#   1. endereços IPv4 de cada interface (comparados com a topologia);
#   2. IP forwarding ativo nos routers;
#   3. rotas: rota por omissão nos PCs/Servidor, rota para todas as sub-redes
#      nos routers (aprendidas por OSPF) e próximo salto ao longo da cadeia
#      R1 -> R2 -> R3 -> R4 nos dois sentidos;
#   4. vizinhos OSPF em estado Full (via vtysh, se existir);
#   5. ping de todos os PCs ao Servidor (e do Servidor ao PC-VoIP);
#      com --firewall (VNF do passo 11 ativa, vnfs/firewall/): o PC-Intruso e
#      o ping Servidor -> PC-VoIP (ligação iniciada do lado do Servidor) têm de
#      ficar bloqueados, os PCs legítimos continuam a chegar ao Servidor, e o
#      R1 tem de ter a cadeia QOS_FW ligada à FORWARD;
#   6. qdiscs do gargalo de 10 Mbit/s no link l9 (R4-Monitor eth1 <-> SW2)
#      nos dois sentidos: tbf na saída da eth1 do R4 (clientes -> Servidor,
#      aplicado por scripts/bottleneck.sh; AVISO se faltar) e limite do CORE
#      na veth do host (Servidor -> clientes); qdisc atual da R3-Policer eth1
#      (informativo).
#
# Onde corre / como se executa (dois modos):
#
#   a) Modo VM (recomendado; validado no CORE 7.5.2) — num terminal normal da
#      VM, FORA dos nós, com a sessão do CORE em Start. Usa `vcmd` para
#      executar comandos em cada nó:
#          sudo bash scripts/check_connectivity.sh
#          sudo bash scripts/check_connectivity.sh --sessao /tmp/pycore.1
#          sudo bash scripts/check_connectivity.sh --firewall   # após o passo 11
#
#   b) Modo nó — dentro do terminal de UM nó do CORE (duplo clique no nó).
#      Só corre as verificações desse nó (identificado pelo hostname):
#          bash /caminho/para/QSI-TP3/scripts/check_connectivity.sh --local
#      Alternativa para verificar um nó isolado (o modo VM é o normal).
#
# Opções:
#   --local           modo nó (só o nó atual)
#   --no NOME         em modo nó, força o nome do nó (em vez de `hostname`)
#   --sessao DIR      diretório da sessão CORE (por omissão: o /tmp/pycore.* mais recente)
#   --firewall        VNF firewall do R1 ativa (passo 11): espera o PC-Intruso
#                     bloqueado, o ping Servidor -> PC-VoIP bloqueado (a firewall
#                     só deixa passar ligações iniciadas pelos PCs) e a cadeia
#                     QOS_FW ligada à FORWARD do R1
#   --no-save         não grava o output em ficheiro (só no ecrã)
#   -h | --help       esta ajuda
#
# Evidência: cada execução grava automaticamente o output (o mesmo do ecrã)
# em <raiz do repo>/experiments/connectivity/check_<AAAAMMDD_HHMMSS>.txt.
# A raiz é obtida a partir da localização deste script, não do diretório
# atual. A pasta é criada se não existir; com sudo, o ficheiro e a pasta
# passam a pertencer a $SUDO_USER. O caminho do ficheiro é impresso no fim.
#
# Código de saída: 0 se não houver nenhum FALHA, 1 caso contrário, 2 em erro
# de utilização ou de ambiente. A gravação não altera o código de saída.
#
# Nota: o OSPF demora ~30-40 s a convergir depois do Start; se as rotas
# falharem logo a seguir ao arranque, espere e volte a correr.
# =============================================================================
set -euo pipefail

# ------------------------------- Parâmetros ---------------------------------
SERVIDOR_IP="10.0.2.10"
VOIP_IP="10.0.1.10"
GW_PCS="10.0.1.1"            # R1-Firewall eth0
GW_SERVIDOR="10.0.2.1"       # R4-Monitor eth1

PING_COUNT=3
PING_TIMEOUT=2               # segundos por resposta

BOTTLENECK_NODE="R4-Monitor"
BOTTLENECK_IFACE="eth1"
BOTTLENECK_RATE_RE='rate (10Mbit|10000Kbit|10000000bit)([^0-9]|$)'
BOTTLENECK_TBF_RE='^qdisc tbf [0-9a-f]*: root'   # tbf de scripts/bottleneck.sh
POLICER_NODE="R3-Policer"
POLICER_IFACE="eth1"
FW_NODE="R1-Firewall"
FW_CADEIA="QOS_FW"           # cadeia de vnfs/firewall/firewall.sh (passo 11)

# Ordem dos nós a verificar
NODES=(PC-VoIP PC-Video PC-Bulk PC-Intruso R1-Firewall R2-Classifier R3-Policer R4-Monitor Servidor)
PCS=(PC-VoIP PC-Video PC-Bulk PC-Intruso)
ROUTERS=(R1-Firewall R2-Classifier R3-Policer R4-Monitor)
INTRUSO="PC-Intruso"

# Endereços esperados por nó: "iface=ip/prefixo ..."
declare -A ADDRS=(
  [PC-VoIP]="eth0=10.0.1.10/24"
  [PC-Video]="eth0=10.0.1.11/24"
  [PC-Bulk]="eth0=10.0.1.12/24"
  [PC-Intruso]="eth0=10.0.1.13/24"
  [R1-Firewall]="eth0=10.0.1.1/24 eth1=10.0.12.1/24"
  [R2-Classifier]="eth0=10.0.12.2/24 eth1=10.0.23.2/24"
  [R3-Policer]="eth0=10.0.23.3/24 eth1=10.0.34.3/24"
  [R4-Monitor]="eth0=10.0.34.4/24 eth1=10.0.2.1/24"
  [Servidor]="eth0=10.0.2.10/24"
)

# Rota por omissão esperada nos hosts
declare -A DEFAULT_GW=(
  [PC-VoIP]="$GW_PCS" [PC-Video]="$GW_PCS" [PC-Bulk]="$GW_PCS" [PC-Intruso]="$GW_PCS"
  [Servidor]="$GW_SERVIDOR"
)

# Sub-redes que todos os routers têm de conhecer
SUBNETS=(10.0.1.0/24 10.0.12.0/24 10.0.23.0/24 10.0.34.0/24 10.0.2.0/24)

# Próximo salto esperado em cada router: "via IP" ou "dev IFACE" (ligação direta)
declare -A NH_TO_SERVIDOR=(
  [R1-Firewall]="via 10.0.12.2" [R2-Classifier]="via 10.0.23.3"
  [R3-Policer]="via 10.0.34.4"  [R4-Monitor]="dev eth1"
)
declare -A NH_TO_PCS=(
  [R1-Firewall]="dev eth0"      [R2-Classifier]="via 10.0.12.1"
  [R3-Policer]="via 10.0.23.2"  [R4-Monitor]="via 10.0.34.3"
)

# Número de vizinhos OSPF esperados (cadeia linear)
declare -A OSPF_NEIGH=(
  [R1-Firewall]=1 [R2-Classifier]=2 [R3-Policer]=2 [R4-Monitor]=1
)
# ----------------------------------------------------------------------------

MODE="vm"
LOCAL_NODE=""
SESS=""
INTRUSO_ESPERADO="alcanca"   # "alcanca" (sem firewall) ou "bloqueado" (com firewall)
SAVE=1                       # 1 = gravar output em experiments/connectivity/

# Ajuda = bloco de comentário do cabeçalho (entre as duas linhas de '=')
usage() { awk 'NR>2 && /^# =+$/ {exit} NR>2 {sub(/^# ?/, ""); print}' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --local)    MODE="local"; shift ;;
    --no)       LOCAL_NODE="${2:?falta o nome do nó}"; shift 2 ;;
    --sessao)   SESS="${2:?falta o diretório da sessão}"; shift 2 ;;
    --firewall) INTRUSO_ESPERADO="bloqueado"; shift ;;
    --no-save)  SAVE=0; shift ;;
    -h|--help)  usage; exit 0 ;;
    *) echo "Opção desconhecida: $1" >&2; usage >&2; exit 2 ;;
  esac
done

# --------------------------- Gravação do output -----------------------------
# Raiz do repositório = pasta-mãe de scripts/, resolvida pela localização do
# script (funciona seja qual for o diretório atual).
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$REPO_ROOT/experiments/connectivity"
LOG=""
TEE_PID=""

# Corre sempre à saída (sucesso, FALHA ou erro): imprime o caminho, fecha o
# pipe para o tee, espera que ele acabe de escrever, corrige o dono dos
# ficheiros e sai com o código de saída original.
finish() {
  local rc=$? grp
  set +e
  echo
  echo "Output gravado em: $LOG"
  exec 1>&3 2>&4 3>&- 4>&-          # repõe o ecrã; o tee recebe EOF
  [ -n "$TEE_PID" ] && wait "$TEE_PID" 2>/dev/null
  if [ -n "${SUDO_USER:-}" ] && [ "$EUID" -eq 0 ]; then
    grp="$(id -gn "$SUDO_USER" 2>/dev/null || echo "$SUDO_USER")"
    chown "$SUDO_USER:$grp" "$LOG" "$LOG_DIR" 2>/dev/null
    # experiments/ também, se tiver sido criada agora como root
    if [ "$(stat -c %u "$REPO_ROOT/experiments" 2>/dev/null)" = "0" ]; then
      chown "$SUDO_USER:$grp" "$REPO_ROOT/experiments" 2>/dev/null
    fi
  fi
  exit "$rc"
}

if [ "$SAVE" -eq 1 ]; then
  CAND="$LOG_DIR/check_$(date +%Y%m%d_%H%M%S).txt"
  if mkdir -p "$LOG_DIR" 2>/dev/null && : >>"$CAND" 2>/dev/null; then
    LOG="$CAND"
    exec 3>&1 4>&2                  # guarda o ecrã original
    exec > >(tee -a "$LOG") 2>&1    # daqui em diante: ecrã + ficheiro
    TEE_PID=$!
    trap finish EXIT
  else
    echo "[AVISO] sem permissão de escrita em $LOG_DIR; o output não será gravado." >&2
  fi
fi

N_OK=0; N_FAIL=0; N_WARN=0
ok()   { N_OK=$((N_OK + 1));     printf '  [OK]    %s\n' "$*"; }
fail() { N_FAIL=$((N_FAIL + 1)); printf '  [FALHA] %s\n' "$*"; }
warn() { N_WARN=$((N_WARN + 1)); printf '  [AVISO] %s\n' "$*"; }
info() { printf '  [INFO]  %s\n' "$*"; }

in_list() { local x="$1"; shift; local e; for e in "$@"; do [ "$e" = "$x" ] && return 0; done; return 1; }

# Executa um comando no nó indicado (via vcmd no modo VM, diretamente no modo nó)
run_on() {
  local node="$1"; shift
  if [ "$MODE" = "vm" ]; then
    vcmd -c "$SESS/$node" -- env LC_ALL=C "$@"   # locale C: output do ping/tc estável
  else
    "$@"
  fi
}

# ------------------------------ Preparação ----------------------------------
if [ "$MODE" = "vm" ]; then
  if [ "$EUID" -ne 0 ]; then echo "Modo VM requer root: sudo bash $0" >&2; exit 2; fi
  if ! command -v vcmd >/dev/null 2>&1; then
    echo "vcmd não encontrado. Corra o script dentro de cada nó com --local." >&2; exit 2
  fi
  if [ -z "$SESS" ]; then
    SESS=$(ls -d /tmp/pycore.* 2>/dev/null | sort -t. -k2 -n | tail -1 || true)
  fi
  if [ -z "$SESS" ] || [ ! -d "$SESS" ]; then
    echo "Nenhuma sessão CORE ativa encontrada (carregue em Start ou use --sessao)." >&2; exit 2
  fi
  TARGETS=("${NODES[@]}")
  echo "Modo VM — sessão: $SESS"
else
  [ -z "$LOCAL_NODE" ] && LOCAL_NODE="$(hostname)"
  if [ -z "${ADDRS[$LOCAL_NODE]+x}" ]; then
    echo "Nó '$LOCAL_NODE' não pertence à topologia. Use --no NOME (ex.: --no R4-Monitor)." >&2; exit 2
  fi
  TARGETS=("$LOCAL_NODE")
  echo "Modo nó — nó: $LOCAL_NODE"
fi
echo "PC-Intruso esperado: $INTRUSO_ESPERADO"
echo "Data: $(date '+%Y-%m-%d %H:%M:%S')"

# ------------------------------ Verificações --------------------------------
check_reachable() {
  local node="$1"
  if [ "$MODE" = "vm" ] && [ ! -S "$SESS/$node" ]; then
    fail "nó $node não encontrado na sessão ($SESS/$node)"; return 1
  fi
  return 0
}

check_addrs() {
  local node="$1" pair ifc want out
  for pair in ${ADDRS[$node]}; do
    ifc="${pair%%=*}"; want="${pair#*=}"
    out=$(run_on "$node" ip -4 -o addr show dev "$ifc" 2>/dev/null || true)
    if grep -qw "inet $want" <<<"$out"; then
      ok "$ifc tem $want"
    else
      fail "$ifc devia ter $want (obtido: $(awk '{print $4}' <<<"$out" | tr '\n' ' '))"
    fi
    if grep -q 'state DOWN' <<<"$(run_on "$node" ip -o link show dev "$ifc" 2>/dev/null || true)"; then
      fail "$ifc está DOWN"
    fi
  done
}

check_forwarding() {
  local node="$1" v
  v=$(run_on "$node" cat /proc/sys/net/ipv4/ip_forward 2>/dev/null || echo "?")
  if [ "$v" = "1" ]; then ok "ip_forward=1"; else fail "ip_forward=$v (devia ser 1)"; fi
}

check_default_route() {
  local node="$1" want="${DEFAULT_GW[$1]}" out
  out=$(run_on "$node" ip -4 route show default 2>/dev/null || true)
  if grep -qw "via $want" <<<"$out"; then
    ok "rota por omissão via $want"
  else
    fail "rota por omissão devia ser via $want (obtido: ${out:-nenhuma})"
  fi
}

check_router_routes() {
  local node="$1" net out proto
  for net in "${SUBNETS[@]}"; do
    out=$(run_on "$node" ip -4 route show "$net" 2>/dev/null || true)
    if [ -n "$out" ]; then
      proto=$(grep -o 'proto [a-z0-9]*' <<<"$out" | head -1 || true)
      ok "rota para $net (${proto:-sem proto})"
    else
      fail "sem rota para $net (OSPF ainda não convergiu?)"
    fi
  done
}

check_next_hop() {
  local node="$1" dst="$2" want="$3" label="$4" out
  out=$(run_on "$node" ip -4 route get "$dst" 2>/dev/null | head -1 || true)
  if [[ "$want" == via* ]]; then
    if grep -qw "$want" <<<"$out"; then ok "$label: $want"; else fail "$label: esperado '$want', obtido '$out'"; fi
  else
    # ligação direta: tem de sair pela interface indicada e sem 'via'
    if grep -qw "$want" <<<"$out" && ! grep -q ' via ' <<<"$out"; then
      ok "$label: direto ($want)"
    else
      fail "$label: esperado direto '$want', obtido '$out'"
    fi
  fi
}

check_ospf() {
  local node="$1" want="${OSPF_NEIGH[$1]}" out n
  if ! out=$(run_on "$node" vtysh -c "show ip ospf neighbor" 2>/dev/null); then
    warn "vtysh indisponível — vizinhos OSPF não verificados (as rotas acima bastam)"
    return
  fi
  n=$(grep -c 'Full' <<<"$out" || true)
  if [ "$n" -ge "$want" ]; then ok "OSPF: $n vizinho(s) Full (esperado $want)"
  else fail "OSPF: $n vizinho(s) Full (esperado $want)"; fi
}

# ping; devolve 0 se houve respostas. Escreve um resumo em PING_SUMMARY.
PING_SUMMARY=""
do_ping() {
  local node="$1" dst="$2" out loss rtt
  out=$(run_on "$node" ping -n -q -c "$PING_COUNT" -W "$PING_TIMEOUT" "$dst" 2>&1 || true)
  loss=$(grep -o '[0-9.]*% packet loss' <<<"$out" | head -1 || true)
  rtt=$(grep -o '= [0-9./]* ms' <<<"$out" | awk -F'[ /]' '{print $3}' || true)
  loss="${loss%% packet loss}"
  PING_SUMMARY="perda ${loss:-?}${rtt:+, RTT médio $rtt ms}"
  [ -n "$loss" ] && [ "${loss%\%}" != "100" ]
}

check_ping_pc() {
  local node="$1"
  if [ "$node" = "$INTRUSO" ] && [ "$INTRUSO_ESPERADO" = "bloqueado" ]; then
    if do_ping "$node" "$SERVIDOR_IP"; then
      fail "ping $SERVIDOR_IP devia estar bloqueado pela firewall ($PING_SUMMARY)"
    else
      ok "ping $SERVIDOR_IP bloqueado, como esperado ($PING_SUMMARY)"
    fi
  else
    if do_ping "$node" "$SERVIDOR_IP"; then
      ok "ping $SERVIDOR_IP ($PING_SUMMARY)"
    else
      fail "ping $SERVIDOR_IP sem resposta ($PING_SUMMARY)"
    fi
  fi
}

check_ping_servidor() {
  if [ "$INTRUSO_ESPERADO" = "bloqueado" ]; then
    # Com a firewall só passam ligações iniciadas pelos PCs: o echo-request do
    # Servidor para o PC-VoIP é tráfego novo do lado do Servidor e é descartado.
    if do_ping Servidor "$VOIP_IP"; then
      fail "ping $VOIP_IP devia estar bloqueado pela firewall (ligação iniciada pelo Servidor; $PING_SUMMARY)"
    else
      ok "ping $VOIP_IP bloqueado pela firewall, como esperado (ligação iniciada pelo Servidor; $PING_SUMMARY)"
    fi
  else
    if do_ping Servidor "$VOIP_IP"; then ok "ping $VOIP_IP ($PING_SUMMARY)"
    else fail "ping $VOIP_IP sem resposta ($PING_SUMMARY)"; fi
  fi
}

# Firewall do R1 (passo 11): só com --firewall
check_firewall() {
  local out n
  out=$(run_on "$FW_NODE" iptables -w -S FORWARD 2>/dev/null || true)
  n=$(grep -Ec -- "^-A FORWARD -j $FW_CADEIA\$" <<<"$out" || true)
  if [ "$n" = "1" ]; then
    ok "firewall ativa: cadeia $FW_CADEIA ligada à FORWARD"
  else
    fail "firewall: $n salto(s) para $FW_CADEIA na FORWARD (esperado 1; ativar com vnfs/firewall/ativar.sh)"
  fi
}

# Gargalo nos dois sentidos (passo 4a):
#   - clientes -> Servidor: tbf de 10 Mbit/s na saída da eth1 do R4, aplicado
#     por scripts/bottleneck.sh depois do Start (AVISO se faltar);
#   - Servidor -> clientes: limite do CORE no l9, na veth do lado do host
#     (FALHA se faltar; só visível no modo VM).
check_bottleneck() {
  local out host_out devs
  out=$(run_on "$BOTTLENECK_NODE" tc qdisc show dev "$BOTTLENECK_IFACE" 2>/dev/null || true)
  info "tc qdisc show dev $BOTTLENECK_IFACE ($BOTTLENECK_NODE):"
  sed 's/^/            /' <<<"${out:-(vazio)}"
  if grep -E "$BOTTLENECK_TBF_RE" <<<"$out" | grep -Eq "$BOTTLENECK_RATE_RE"; then
    ok "tbf de 10 Mbit/s na saída de $BOTTLENECK_NODE $BOTTLENECK_IFACE (sentido clientes -> Servidor)"
  else
    warn "sem tbf de 10 Mbit/s em $BOTTLENECK_NODE $BOTTLENECK_IFACE: o sentido clientes -> Servidor não está limitado — correr na VM: sudo bash $SCRIPT_DIR/bottleneck.sh"
  fi
  # O CORE 7.5.2 aplica o bandwidth do l9 na veth do lado do host (namespace
  # principal da VM), não dentro do nó. No modo VM procura-se lá.
  if [ "$MODE" = "vm" ]; then
    host_out=$(tc qdisc show 2>/dev/null || true)
    devs=$(grep -E "$BOTTLENECK_RATE_RE" <<<"$host_out" | grep -o 'dev [^ ]*' | sort -u | tr '\n' ' ' || true)
    if [ -n "$devs" ]; then
      ok "limite de 10 Mbit/s aplicado pelo CORE no lado do host: $devs(sentido Servidor -> clientes)"
    else
      fail "limite de 10 Mbit/s do CORE não encontrado no host (sentido Servidor -> clientes; verificar bandwidth do link l9)"
    fi
  else
    warn "limite do CORE (sentido Servidor -> clientes) não visível dentro do nó — confirmar na VM com: tc qdisc show | grep -E '10Mbit'"
  fi
}

check_policer_qdisc() {
  local out
  out=$(run_on "$POLICER_NODE" tc qdisc show dev "$POLICER_IFACE" 2>/dev/null || true)
  info "tc qdisc show dev $POLICER_IFACE ($POLICER_NODE) — informativo (shaper do passo 13):"
  sed 's/^/            /' <<<"${out:-(vazio)}"
}

# ------------------------------ Execução ------------------------------------
for node in "${TARGETS[@]}"; do
  echo
  echo "=== $node ==="
  check_reachable "$node" || continue
  check_addrs "$node"
  if in_list "$node" "${ROUTERS[@]}"; then
    check_forwarding "$node"
    check_router_routes "$node"
    check_next_hop "$node" "$SERVIDOR_IP" "${NH_TO_SERVIDOR[$node]}" "próximo salto para $SERVIDOR_IP"
    check_next_hop "$node" "$VOIP_IP"     "${NH_TO_PCS[$node]}"      "próximo salto para $VOIP_IP"
    check_ospf "$node"
    if [ "$node" = "$FW_NODE" ] && [ "$INTRUSO_ESPERADO" = "bloqueado" ]; then check_firewall; fi
    if [ "$node" = "$BOTTLENECK_NODE" ]; then check_bottleneck; fi
    if [ "$node" = "$POLICER_NODE" ]; then check_policer_qdisc; fi
  else
    check_default_route "$node"
    if in_list "$node" "${PCS[@]}"; then
      check_ping_pc "$node"
    else
      check_ping_servidor
    fi
  fi
done

echo
echo "=== Resumo: $N_OK OK, $N_FAIL FALHA, $N_WARN AVISO ==="
if [ "$N_FAIL" -eq 0 ]; then exit 0; else exit 1; fi
