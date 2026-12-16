#!/usr/bin/env bash
# =============================================================================
# monitor.sh — VNF Monitorização no R4-Monitor (passo 14)
#
# Corre no R4-Monitor (via vcmd a partir da VM, ou no terminal do nó). A VNF
# tem duas partes, as duas dentro do R4:
#   1) regras de CONTAGEM na tabela mangle (cadeia própria QOS_MON, ligada à
#      FORWARD por um único salto). Uma regra por classe DSCP e por interface
#      de saída, com alvo RETURN: não alteram os pacotes, só contam bytes e
#      pacotes. Mostram o débito por classe no fim da cadeia, ou seja, que as
#      marcas do R2 chegam ao R4:
#        QOS_MON  1 -o eth1 -m dscp --dscp 46 (EF)   mon-eth1-EF    RETURN
#                 2 -o eth1 -m dscp --dscp 34 (AF41) mon-eth1-AF41  RETURN
#                 3 -o eth1 (resto: BE e outros)     mon-eth1-BE    RETURN
#                 4-6 o mesmo com -o eth0 (sentido Servidor -> PCs)
#      eth1 = PCs -> Servidor (passa no tbf do gargalo); eth0 = respostas.
#   2) o exporter Prometheus (exporter.py servir, só biblioteca padrão) em
#      background, com pidfile, em http://<R4>:9100/metrics: contadores de
#      interface (/proc/net/dev), `tc -s qdisc` (tbf da eth1) e os contadores
#      da QOS_MON por classe. Lista das métricas: README.md (secção "VNF
#      Monitorização no R4") e cabeçalho do exporter.py.
# No modo VM, `ativar` arranca também o PROXY na VM (fora dos nós): escuta em
# 0.0.0.0:9101 e vai buscar /metrics ao R4 por vcmd. É o caminho do Prometheus
# do passo 14b (decisão "Acesso às métricas do R4"; a topologia não muda).
# As métricas do R3 (classes htb, police) não são do R4: ver `policer.sh estado`.
#
# Onde corre / como se executa (dois modos, como vnfs/policer/policer.sh):
#   a) Modo VM (omissão) — num terminal da VM, FORA dos nós, sessão em Start:
#          sudo bash /home/core/qsi/vnfs/monitor/monitor.sh ativar
#          sudo bash /home/core/qsi/vnfs/monitor/monitor.sh estado
#          sudo bash /home/core/qsi/vnfs/monitor/monitor.sh recolher -t 30
#          sudo bash /home/core/qsi/vnfs/monitor/monitor.sh desativar
#          curl -s http://127.0.0.1:9101/metrics     # pelo proxy (ou python3 exporter.py obter --url ...)
#      (atalhos: ativar.sh, desativar.sh, estado.sh e teste.sh na mesma pasta)
#   b) Modo nó — no terminal do nó R4-Monitor no CORE (caminho absoluto):
#          bash /home/core/qsi/vnfs/monitor/monitor.sh ativar --local
#      (sem proxy: só existe na VM). Recusa correr noutro nó.
#
# Ações:
#   ativar      recria a cadeia QOS_MON (contadores a zero), garante um só
#               salto na FORWARD, pára o exporter anterior e arranca um novo,
#               espera que /metrics responda; no modo VM arranca o proxy
#               (idempotente: correr 2 vezes deixa 1 processo, 6 regras, 1 salto)
#   desativar   pára o proxy e o exporter, tira o salto e apaga a cadeia
#               (idempotente)
#   estado      regras com contadores, processo, amostra das métricas e
#               proxy. Código 0 se ativa e completa, 3 se inativa, 1 se
#               incompleta
#   recolher    grava as métricas em CSV durante -t s (coletor.py), em
#               -o DIR (omissão: experiments/monitor/<AAAAMMDD_HHMMSS>/)
#
# Opções:
#   --local            modo nó (no terminal do R4-Monitor)
#   --sessao DIR       sessão CORE (omissão: o /tmp/pycore.* mais recente)
#   --sem-proxy        (ativar, modo VM) não arranca o proxy na VM
#   -t SEG             (recolher) duração (omissão: REC_DURACAO)
#   -i SEG             (recolher) intervalo entre amostras (omissão: REC_INTERVALO)
#   -o DIR             (recolher) pasta de saída
#   -h | --help        esta ajuda
#
# Código de saída: 0 sucesso, 1 não ficou como esperado, 2 erro de
# utilização ou de ambiente, 3 (só estado) inativa.
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# ------------------------------- Parâmetros ---------------------------------
NODE="R4-Monitor"
PY="$SCRIPT_DIR/exporter.py"
COLETOR="$SCRIPT_DIR/coletor.py"
PORTA=9100;  ENDERECO="0.0.0.0"          # exporter dentro do R4
PORTA_PROXY=9101; ENDERECO_PROXY="0.0.0.0"  # proxy na VM (Prometheus: 127.0.0.1:9101)
CADEIA="QOS_MON"                         # cadeia de contagem (tabela mangle)
OIFS=(eth1 eth0)                         # interfaces de saída contadas
CLASSES_DSCP=("EF:46" "AF41:34")         # classe:DSCP; o resto conta como BE
CLASSE_RESTO="BE"
REC_DURACAO=30; REC_INTERVALO=1          # recolher
ESPERA_METRICAS=25                       # x 0,2 s à espera de /metrics
# ----------------------------------------------------------------------------
N_REGRAS=$(( ${#OIFS[@]} * (${#CLASSES_DSCP[@]} + 1) ))
# padrões com [e] para o pgrep/pkill não apanharem a própria linha de comando (nem o vcmd)
PADRAO_EXP='monitor/[e]xporter\.py servir'
PADRAO_PROXY='monitor/[e]xporter\.py proxy'

ACAO=""; MODO="vm"; SESS=""; PROXY=1; REC_T="$REC_DURACAO"; REC_I="$REC_INTERVALO"; REC_O=""
usage() { awk 'NR>2 && /^# =+$/ {exit} NR>2 {sub(/^# ?/, ""); print}' "$0"; }
while [ $# -gt 0 ]; do
  case "$1" in
    ativar|desativar|estado|recolher) ACAO="$1"; shift ;;
    --local)     MODO="local"; shift ;;
    --sessao)    SESS="${2:?falta o diretório da sessão}"; shift 2 ;;
    --sem-proxy) PROXY=0; shift ;;
    -t)          REC_T="${2:?falta a duração}"; shift 2 ;;
    -i)          REC_I="${2:?falta o intervalo}"; shift 2 ;;
    -o)          REC_O="${2:?falta a pasta}"; shift 2 ;;
    -h|--help)   usage; exit 0 ;;
    *) echo "Opção desconhecida: $1 (ver --help)" >&2; exit 2 ;;
  esac
done
[ -n "$ACAO" ] || { echo "Falta a ação: ativar | desativar | estado | recolher (ver --help)" >&2; exit 2; }
[ "$EUID" -eq 0 ] || { echo "É preciso root: sudo bash $0 ... (no terminal do nó já se é root)" >&2; exit 2; }
[ -f "$PY" ] && [ -f "$COLETOR" ] || { echo "Em falta: $PY ou $COLETOR" >&2; exit 2; }

# LC_ALL=C: a VM está em pt_PT; o output das ferramentas fica sempre igual
if [ "$MODO" = "vm" ]; then
  command -v vcmd >/dev/null 2>&1 || { echo "vcmd não encontrado: correr na VM, ou no terminal do $NODE com --local" >&2; exit 2; }
  [ -n "$SESS" ] || SESS=$(ls -d /tmp/pycore.* 2>/dev/null | sort -t. -k2 -n | tail -1 || true)
  [ -n "$SESS" ] && [ -S "$SESS/$NODE" ] || { echo "Nó $NODE não encontrado (sessão CORE em Start? --sessao)" >&2; exit 2; }
  no() { vcmd -c "$SESS/$NODE" -- env LC_ALL=C "$@" </dev/null; }
else
  [ "$(hostname)" = "$NODE" ] || { echo "Este nó é '$(hostname)', não o $NODE" >&2; exit 2; }
  no() { env LC_ALL=C "$@" </dev/null; }
fi

ipt() { no iptables -w -t mangle "$@"; }
n_saltos() { ipt -S FORWARD 2>/dev/null | grep -c -- "-j $CADEIA\b" || true; }
tem_cadeia() { ipt -S "$CADEIA" >/dev/null 2>&1; }
n_regras() { ipt -S "$CADEIA" 2>/dev/null | grep -c "^-A $CADEIA " || true; }
exp_pid() { no python3 "$PY" estado 2>/dev/null | sed -n 's/.*PID \([0-9]*\).*/\1/p' || true; }
exp_vivo() { no python3 "$PY" estado >/dev/null 2>&1; }
metricas() { no python3 "$PY" obter --porta "$PORTA" 2>/dev/null; }
# capturar primeiro e só depois procurar (com pipefail, um `| grep -q` pode dar SIGPIPE ao produtor)
up() { local m; m="$("$@" 2>/dev/null)" || return 1; grep -q '^qos_exporter_up 1' <<<"$m"; }
proxy_url() { echo "http://127.0.0.1:$PORTA_PROXY/metrics"; }
proxy_vivo() { python3 "$PY" estado --proxy >/dev/null 2>&1; }

tirar_saltos() { while ipt -D FORWARD -j "$CADEIA" 2>/dev/null; do :; done
                 while ipt -D FORWARD -m comment --comment mon-salto -j "$CADEIA" 2>/dev/null; do :; done; }
parar_exporter() {
  no python3 "$PY" parar >/dev/null 2>&1 || true
  no pkill -f "$PADRAO_EXP" 2>/dev/null || true      # processos sem pidfile (fallback)
}
parar_proxy() {
  [ "$MODO" = "vm" ] || return 0
  python3 "$PY" parar --proxy >/dev/null 2>&1 || true
  pkill -f "$PADRAO_PROXY" 2>/dev/null || true
}
completo() { [ "$(n_saltos)" -eq 1 ] && [ "$(n_regras)" -eq "$N_REGRAS" ] && exp_vivo && up metricas; }

fix_owner() {
  if [ -n "${SUDO_USER:-}" ]; then
    local grp; grp="$(id -gn "$SUDO_USER" 2>/dev/null || echo "$SUDO_USER")"
    chown -R "$SUDO_USER:$grp" "$1" 2>/dev/null || true
  fi
}

case "$ACAO" in
  ativar)
    # módulos do match dscp e do comment (no host; a namespace do nó usa o kernel da VM)
    if [ "$MODO" = "vm" ]; then modprobe xt_dscp 2>/dev/null || true; modprobe xt_comment 2>/dev/null || true; fi
    parar_proxy
    parar_exporter
    # regras de contagem: recriar a cadeia (contadores a zero) e um só salto
    tirar_saltos
    ipt -N "$CADEIA" 2>/dev/null || ipt -F "$CADEIA"
    erro_regra() { echo "[FALHA] não foi possível criar as regras de contagem no $NODE (na VM: sudo modprobe xt_dscp xt_comment)" >&2; exit 1; }
    for oif in "${OIFS[@]}"; do
      for cd in "${CLASSES_DSCP[@]}"; do
        ipt -A "$CADEIA" -o "$oif" -m dscp --dscp "${cd#*:}" -m comment --comment "mon-$oif-${cd%%:*}" -j RETURN || erro_regra
      done
      ipt -A "$CADEIA" -o "$oif" -m comment --comment "mon-$oif-$CLASSE_RESTO" -j RETURN || erro_regra
    done
    ipt -I FORWARD 1 -m comment --comment mon-salto -j "$CADEIA" || erro_regra
    # exporter (o --daemon faz fork duplo e escreve o pidfile)
    if ! no python3 "$PY" servir --daemon --porta "$PORTA" --endereco "$ENDERECO" --no "$NODE"; then
      echo "[FALHA] o exporter não arrancou no $NODE (log: /tmp/qsi-mon/exporter.log)" >&2; exit 1
    fi
    for _ in $(seq 1 "$ESPERA_METRICAS"); do up metricas && break; sleep 0.2; done
    if ! completo; then
      echo "[FALHA] monitor incompleto no $NODE: saltos $(n_saltos)/1, regras $(n_regras)/$N_REGRAS," \
           "exporter $(exp_vivo && echo vivo || echo parado)" >&2
      no tail -n 10 /tmp/qsi-mon/exporter.log >&2 2>/dev/null || true
      exit 1
    fi
    echo "[OK] monitor ativo no $NODE: $N_REGRAS regras de contagem em mangle/$CADEIA (${OIFS[*]});" \
         "exporter PID $(exp_pid) em http://$ENDERECO:$PORTA/metrics (dentro do nó)"
    if [ "$MODO" = "vm" ] && [ "$PROXY" -eq 1 ]; then
      if ! python3 "$PY" proxy --daemon --sessao "$SESS" --no "$NODE" --porta "$PORTA_PROXY" \
             --endereco "$ENDERECO_PROXY" --porta-exporter "$PORTA" </dev/null; then
        echo "[FALHA] o proxy não arrancou na VM (porta $PORTA_PROXY ocupada? log: /tmp/qsi-mon/proxy.log)" >&2; exit 1
      fi
      ok=0
      for _ in $(seq 1 "$ESPERA_METRICAS"); do
        if up python3 "$PY" obter --url "$(proxy_url)"; then ok=1; break; fi
        sleep 0.2
      done
      [ "$ok" -eq 1 ] || { echo "[FALHA] o proxy não responde em $(proxy_url)" >&2; exit 1; }
      echo "[OK] proxy na VM em $(proxy_url) (Prometheus do passo 14b: target 127.0.0.1:$PORTA_PROXY)"
    fi
    ;;

  desativar)
    parar_proxy
    parar_exporter
    tirar_saltos
    ipt -F "$CADEIA" 2>/dev/null || true
    ipt -X "$CADEIA" 2>/dev/null || true
    if [ "$(n_saltos)" -ne 0 ] || tem_cadeia || exp_vivo; then
      echo "[FALHA] o monitor não ficou desativado (saltos $(n_saltos), cadeia $(tem_cadeia && echo sim || echo não))" >&2; exit 1
    fi
    if [ "$MODO" = "vm" ] && proxy_vivo; then echo "[FALHA] o proxy continua a correr" >&2; exit 1; fi
    echo "[OK] monitor desativado no $NODE (sem exporter, sem $CADEIA)"
    ;;

  estado)
    echo "== iptables -t mangle -L FORWARD -v -x -n ($NODE)"
    ipt -L FORWARD -v -x -n 2>&1 | sed 's/^/  /' || true
    echo "== iptables -t mangle -L $CADEIA -v -x -n"
    ipt -L "$CADEIA" -v -x -n 2>&1 | sed 's/^/  /' || true
    echo "== exporter"
    no python3 "$PY" estado 2>&1 | sed 's/^/  /' || true
    echo "== métricas (amostra de /metrics)"
    M="$(metricas || true)"
    if [ -n "$M" ]; then
      grep -E '^qos_(exporter_up|class_bytes_total|tbf_(sent_bytes|dropped|backlog_bytes)|iface_bytes_total\{.*eth1)' <<<"$M" | sed 's/^/  /' || true
    else
      echo "  (sem resposta em 127.0.0.1:$PORTA dentro do $NODE)"
    fi
    if [ "$MODO" = "vm" ]; then
      echo "== proxy na VM"
      python3 "$PY" estado --proxy 2>&1 | sed 's/^/  /' || true
      if proxy_vivo; then echo "  $(proxy_url)"; fi
    fi
    if completo; then echo "ESTADO: ativo"; exit 0; fi
    if [ "$(n_saltos)" -eq 0 ] && ! tem_cadeia && ! exp_vivo; then echo "ESTADO: inativo"; exit 3; fi
    echo "ESTADO: incompleto (saltos $(n_saltos)/1, regras $(n_regras)/$N_REGRAS, exporter" \
         "$(exp_vivo && echo vivo || echo parado); correr ativar ou desativar)"; exit 1
    ;;

  recolher)
    [[ "$REC_T" =~ ^[0-9]+([.][0-9]+)?$ ]] || { echo "-t inválido: $REC_T" >&2; exit 2; }
    up metricas || { echo "[FALHA] o exporter não responde no $NODE (correr ativar)" >&2; exit 1; }
    if [ -z "$REC_O" ]; then
      REC_O="$REPO_ROOT/experiments/monitor/$(date +%Y%m%d_%H%M%S)"
    fi
    mkdir -p "$REC_O"
    if [ "$MODO" = "vm" ]; then
      FONTE=(--vcmd "$SESS" --no "$NODE" --porta "$PORTA")
    else
      FONTE=(--url "http://127.0.0.1:$PORTA/metrics")
    fi
    rc=0
    python3 "$COLETOR" "${FONTE[@]}" -t "$REC_T" -i "$REC_I" -o "$REC_O" </dev/null || rc=$?
    fix_owner "$REC_O"
    echo "Resultados em $REC_O (metricas.csv, debito.csv, resumo.txt)"
    exit "$rc"
    ;;
esac
