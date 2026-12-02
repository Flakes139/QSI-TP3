#!/usr/bin/env bash
# =============================================================================
# firewall.sh — VNF Controlo de Acesso no R1-Firewall (passo 11)
#
# Corre no R1-Firewall (via vcmd a partir da VM, ou no terminal do nó). Aplica
# regras iptables (tabela filter) em cadeias próprias, ligadas à FORWARD por
# UMA regra de salto. Não altera a política da FORWARD (fica ACCEPT) nem
# outras regras: desativar remove o salto e as cadeias e repõe tudo como
# estava. O controlo de acesso olha para o EMISSOR (decisão "Controlo de
# acesso" do ESTADO.md); a classificação por destino é do R2 (passo 12).
#
# Cadeias (ordem de avaliação; cada regra tem um comentário fw-*/fwi-*/fws-*
# que identifica os contadores em `estado`):
#   FORWARD:  -j QOS_FW (1.ª regra)
#   QOS_FW
#     1 fw-estado       ESTABLISHED,RELATED -> ACCEPT (tudo menos ICMP)
#     2 fw-estado-icmp  ICMP ESTABLISHED,RELATED, exceto echo-request -> ACCEPT
#                       (respostas ao ping e erros ICMP). O echo-request fica
#                       de fora de propósito: o conntrack junta os pings da
#                       mesma sessão (mesmo id) numa ligação ESTABLISHED, e o
#                       limite de taxa só se aplicaria ao 1.º ping.
#     3 fw-intruso      origem 10.0.1.13 -> QOS_FW_INTRUSO (antes das regras
#                       de aceitação: o intruso nunca chega a elas)
#     4-6 fw-legit-<IP> PCs legítimos (10.0.1.10-12), entrada eth0, destino
#                       10.0.2.10 -> QOS_FW_SERV
#     7 fw-log          LOG "FW-DROP " (limitado)
#     8 fw-drop         DROP (o resto: serviços não autorizados dos PCs
#                       legítimos, ligações iniciadas do lado do Servidor, ...)
#   QOS_FW_INTRUSO (identifica o intruso pela origem e pelos serviços tentados)
#     1-6 fwi-ssh, fwi-http, fwi-iperf-tcp, fwi-iperf-udp, fwi-sondas-udp,
#         fwi-icmp      só contam (sem alvo): 22/tcp, 80/tcp, 5201-5203/tcp,
#                       5201-5203/udp, 5211-5213/udp, ICMP
#     7 fwi-log         LOG "FW-INTRUSO " (limitado)
#     8 fwi-drop        DROP de tudo o que vem do intruso
#   QOS_FW_SERV (só PCs legítimos -> 10.0.2.10)
#     1-6 fws-*         5201/udp+tcp (VoIP + controlo do iperf3), 5202/udp+tcp
#                       (vídeo + controlo), 5203/tcp (bulk), 5211-5213/udp
#                       (sondas de RTT), estado NEW -> ACCEPT
#     7 fws-icmp        echo-request com limite 10/s, rajada 20 -> ACCEPT
#                       (limite agregado dos 3 PCs: uma só regra)
#     8 fws-icmp-log    LOG "FW-ICMP-EXC " (limitado)   (excesso de ping)
#     9 fws-icmp-drop   DROP                             (excesso de ping)
#     (o resto volta à QOS_FW e acaba em fw-log + fw-drop)
#
# O tráfego de retorno (Servidor -> PCs) e os testes iperf3 -R passam pela
# regra 1, porque a ligação é sempre iniciada pelo PC. O OSPF (INPUT/OUTPUT
# do próprio R1) e o ARP não passam na FORWARD: não são afetados.
#
# Registo (LOG): numa namespace que não a inicial, o kernel só escreve as
# mensagens do LOG se, no host (VM), net.netfilter.nf_log_all_netns=1. A
# opção --log-host liga-o (só no modo VM). Os contadores por regra (estado)
# funcionam sempre e são a evidência principal.
#
# Onde corre / como se executa (dois modos, como scripts/bottleneck.sh):
#   a) Modo VM (omissão) — num terminal da VM, FORA dos nós, com a sessão em
#      Start; usa vcmd para correr o iptables no R1-Firewall:
#          sudo bash /home/core/qsi/vnfs/firewall/firewall.sh ativar
#          sudo bash /home/core/qsi/vnfs/firewall/firewall.sh estado
#          sudo bash /home/core/qsi/vnfs/firewall/firewall.sh desativar
#          sudo bash /home/core/qsi/vnfs/firewall/firewall.sh ativar --sessao /tmp/pycore.1
#      (atalhos: ativar.sh, desativar.sh e estado.sh na mesma pasta)
#   b) Modo nó — no terminal do nó R1-Firewall no CORE (caminho absoluto):
#          bash /home/core/qsi/vnfs/firewall/firewall.sh ativar --local
#      Recusa correr noutro nó.
#
# Ações:
#   ativar        cria/reconstrói as cadeias e liga a QOS_FW à FORWARD
#                 (idempotente: correr 2 vezes dá as mesmas regras, sem
#                 duplicados; os contadores voltam a zero)
#   desativar     remove o salto e as cadeias (idempotente) e repõe o
#                 rp_filter se o --anti-spoofing o tiver alterado
#   estado        regras com contadores (iptables -L <cadeia> -v -n -x
#                 --line-numbers), rp_filter e LOG recentes; código 0 se a
#                 firewall estiver ativa e completa, 3 se inativa, 1 se incompleta
#   zerar         põe os contadores das cadeias a zero
#
# Opções:
#   --local          modo nó (corre o iptables diretamente, no nó atual)
#   --sessao DIR     diretório da sessão CORE (omissão: o /tmp/pycore.* mais recente)
#   --anti-spoofing  (com ativar) rp_filter=1 no R1 (all, default, eth0, eth1):
#                    descarta pacotes cuja origem não seria encaminhada de volta
#                    pela interface de entrada (ex.: um IP de 10.0.2.0/24 a
#                    entrar pela eth0). Não impede o intruso de usar o IP de
#                    outro PC da mesma sub-rede (isso exigiria associar IP a
#                    MAC). Desligado por omissão; o valor anterior é reposto
#                    pelo desativar (ou por um ativar sem esta opção)
#   --log-host       (modo VM) net.netfilter.nf_log_all_netns=1 na VM, para
#                    as mensagens FW-* aparecerem no dmesg
#   -h | --help      esta ajuda
#
# Código de saída: 0 em sucesso, 1 se as regras não ficarem como esperado,
# 2 em erro de utilização ou de ambiente, 3 (estado) se a firewall estiver
# inativa.
# =============================================================================
set -euo pipefail

# ------------------------------- Parâmetros ---------------------------------
NODE="R1-Firewall"
IF_PCS="eth0"                          # R1 eth0 10.0.1.1/24 (SW1, PCs)
IF_CADEIA="eth1"                       # R1 eth1 10.0.12.1/24 (R2-Classifier)
SERVER_IP="10.0.2.10"
PCS_LEGIT=(10.0.1.10 10.0.1.11 10.0.1.12)   # PC-VoIP, PC-Video, PC-Bulk
INTRUSO_IP="10.0.1.13"                 # PC-Intruso
# Serviços autorizados para os PCs legítimos: "protocolo porta(s) comentário"
SERVICOS=(
  "udp 5201 fws-voip-udp"              # VoIP (dados)
  "tcp 5201 fws-voip-tcp"              # VoIP (controlo do iperf3)
  "udp 5202 fws-video-udp"             # Vídeo (dados)
  "tcp 5202 fws-video-tcp"             # Vídeo (controlo do iperf3)
  "tcp 5203 fws-bulk-tcp"              # Bulk
  "udp 5211:5213 fws-sondas-udp"       # sondas de RTT EF/AF41/BE (passo 5a)
)
ICMP_LIMIT="10/s"                      # ping dos PCs legítimos (opção A)
ICMP_BURST=20
# Serviços tentados pelo intruso, só contados (identificação): "proto porta(s) comentário"
INTRUSO_CONTAGEM=(
  "tcp 22 fwi-ssh"
  "tcp 80 fwi-http"
  "tcp 5201:5203 fwi-iperf-tcp"
  "udp 5201:5203 fwi-iperf-udp"
  "udp 5211:5213 fwi-sondas-udp"
  "icmp - fwi-icmp"
)
LOG_LIMIT="10/min"                     # limite das mensagens LOG (por regra)
LOG_BURST=10
LOG_PREFIX_INTRUSO="FW-INTRUSO "
LOG_PREFIX_DROP="FW-DROP "
LOG_PREFIX_ICMP="FW-ICMP-EXC "
CH="QOS_FW"                            # cadeia principal (ligada à FORWARD)
CH_INTRUSO="QOS_FW_INTRUSO"
CH_SERV="QOS_FW_SERV"
CADEIAS=("$CH" "$CH_INTRUSO" "$CH_SERV")
RP_IFS=(all default "$IF_PCS" "$IF_CADEIA")
RP_ESTADO="/tmp/qsi-fw-${NODE}-rp_filter.antes"   # rp_filter anterior (--anti-spoofing)
# ----------------------------------------------------------------------------

# Número de regras esperado em cada cadeia
N_CH=$((2 + 1 + ${#PCS_LEGIT[@]} + 2))
N_CH_INTRUSO=$((${#INTRUSO_CONTAGEM[@]} + 2))
N_CH_SERV=$((${#SERVICOS[@]} + 3))

MODE="vm"
ACTION=""
SESS=""
ANTI_SPOOF=0
LOG_HOST=0

usage() { awk 'NR>2 && /^# =+$/ {exit} NR>2 {sub(/^# ?/, ""); print}' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    ativar|desativar|estado|zerar)
      [ -z "$ACTION" ] || { echo "Só uma ação de cada vez ($ACTION, $1)." >&2; exit 2; }
      ACTION="$1"; shift ;;
    --local)         MODE="local"; shift ;;
    --sessao)        SESS="${2:?falta o diretório da sessão}"; shift 2 ;;
    --anti-spoofing) ANTI_SPOOF=1; shift ;;
    --log-host)      LOG_HOST=1; shift ;;
    -h|--help)       usage; exit 0 ;;
    *) echo "Opção desconhecida: $1" >&2; usage >&2; exit 2 ;;
  esac
done
[ -n "$ACTION" ] || { echo "Falta a ação: ativar | desativar | estado | zerar" >&2; usage >&2; exit 2; }
if [ "$ANTI_SPOOF" -eq 1 ] && [ "$ACTION" != "ativar" ]; then
  echo "--anti-spoofing só se usa com ativar." >&2; exit 2
fi

# Executa um comando no R1 (via vcmd no modo VM, diretamente no modo nó)
run_on_node() {
  if [ "$MODE" = "vm" ]; then
    vcmd -c "$SESS/$NODE" -- "$@"
  else
    "$@"
  fi
}
ipt() { run_on_node iptables -w "$@" </dev/null; }

# ------------------------------ Preparação ----------------------------------
if [ "$EUID" -ne 0 ]; then
  echo "É preciso root para alterar o iptables: sudo bash $0 ... (no terminal do nó já se é root)" >&2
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
  echo "Modo VM — sessão: $SESS — nó: $NODE — ação: $ACTION"
else
  if [ "$(hostname)" != "$NODE" ]; then
    echo "Este nó é '$(hostname)', não $NODE. Abra o terminal do $NODE ou use o modo VM." >&2
    exit 2
  fi
  if [ "$LOG_HOST" -eq 1 ]; then
    echo "--log-host só funciona no modo VM (o sysctl é do host)." >&2; exit 2
  fi
  echo "Modo nó — nó: $NODE — ação: $ACTION"
fi

if ! ipt -S FORWARD >/dev/null 2>&1; then
  echo "Não foi possível correr o iptables em $NODE (instalado? root?)." >&2; exit 2
fi
if ! run_on_node ip link show dev "$IF_PCS" >/dev/null 2>&1; then
  echo "Interface $IF_PCS não existe em $NODE." >&2; exit 2
fi

# ------------------------------- Funções ------------------------------------
cadeia_existe() { ipt -S "$1" >/dev/null 2>&1; }
n_regras() { ipt -S "$1" 2>/dev/null | grep -c '^-A ' || true; }
n_saltos() { ipt -S FORWARD 2>/dev/null | grep -Ec -- "^-A FORWARD -j $CH\$" || true; }
politica() { ipt -S FORWARD 2>/dev/null | awk '/^-P FORWARD /{print $3}'; }

# rp_filter: guarda o valor anterior no nó e põe 1; repor lê o ficheiro e apaga-o
rp_ler() { run_on_node cat "/proc/sys/net/ipv4/conf/$1/rp_filter" </dev/null 2>/dev/null || echo "?"; }
rp_repor() {
  local linha i v
  linha="$(run_on_node cat "$RP_ESTADO" </dev/null 2>/dev/null || true)"
  [ -n "$linha" ] || return 0
  for par in $linha; do
    i="${par%%=*}"; v="${par#*=}"
    [[ "$v" =~ ^[0-2]$ ]] || continue
    run_on_node sysctl -qw "net.ipv4.conf.$i.rp_filter=$v" </dev/null || true
  done
  run_on_node rm -f "$RP_ESTADO" </dev/null
  echo "[OK] rp_filter reposto ($linha)"
}
rp_ativar() {
  local i linha=""
  for i in "${RP_IFS[@]}"; do linha="$linha $i=$(rp_ler "$i")"; done
  linha="${linha# }"
  run_on_node sh -c "printf '%s\n' '$linha' > '$RP_ESTADO'" </dev/null
  for i in "${RP_IFS[@]}"; do run_on_node sysctl -qw "net.ipv4.conf.$i.rp_filter=1" </dev/null; done
  echo "[OK] anti-spoofing: rp_filter=1 em ${RP_IFS[*]} (antes: $linha)"
}
rp_mostrar() {
  local i linha=""
  for i in "${RP_IFS[@]}"; do linha="$linha $i=$(rp_ler "$i")"; done
  echo "rp_filter:${linha}$(run_on_node test -f "$RP_ESTADO" </dev/null 2>/dev/null && echo '  (alterado pelo --anti-spoofing)' || true)"
}

remover() {
  local c n=0
  while ipt -D FORWARD -j "$CH" 2>/dev/null; do n=$((n + 1)); done
  for c in "${CADEIAS[@]}"; do if cadeia_existe "$c"; then ipt -F "$c"; fi; done
  for c in "${CADEIAS[@]}"; do if cadeia_existe "$c"; then ipt -X "$c"; fi; done
  echo "$n"
}

# Verifica que a firewall está completa; escreve [OK]/[FALHA]; devolve 0 se tudo certo
verificar() {
  local rc=0 c n esperado
  n="$(n_saltos)"
  if [ "$n" = "1" ]; then echo "[OK] FORWARD com 1 salto para $CH"
  else echo "[FALHA] FORWARD com $n salto(s) para $CH (esperado 1)"; rc=1; fi
  if [ "$(ipt -S FORWARD | grep -E '^-A FORWARD ' | head -1)" = "-A FORWARD -j $CH" ]; then
    echo "[OK] o salto para $CH é a 1.ª regra da FORWARD"
  else
    echo "[AVISO] o salto para $CH não é a 1.ª regra da FORWARD (regras anteriores são avaliadas antes)"
  fi
  for c in "$CH:$N_CH" "$CH_INTRUSO:$N_CH_INTRUSO" "$CH_SERV:$N_CH_SERV"; do
    esperado="${c#*:}"; c="${c%%:*}"
    n="$(n_regras "$c")"
    if [ "$n" = "$esperado" ]; then echo "[OK] cadeia $c com $n regras"
    else echo "[FALHA] cadeia $c com $n regras (esperado $esperado)"; rc=1; fi
  done
  [ "$(politica)" = "ACCEPT" ] || echo "[AVISO] política da FORWARD = $(politica) (esta VNF não a altera)"
  return "$rc"
}

log_host() {
  local f="/proc/sys/net/netfilter/nf_log_all_netns"
  [ "$MODE" = "vm" ] || return 0
  if [ ! -e "$f" ]; then echo "nf_log_all_netns: não existe neste kernel (LOG das namespaces sempre visível ou indisponível)"; return 0; fi
  if [ "$LOG_HOST" -eq 1 ] && [ "$(cat "$f")" != "1" ]; then
    sysctl -qw net.netfilter.nf_log_all_netns=1 && echo "[OK] net.netfilter.nf_log_all_netns=1 na VM (LOG das namespaces visível no dmesg)"
  fi
  if [ "$(cat "$f")" = "1" ]; then
    echo "LOG: visível no dmesg da VM (nf_log_all_netns=1): sudo dmesg | grep -E 'FW-(INTRUSO|DROP|ICMP-EXC)'"
  else
    echo "LOG: nf_log_all_netns=0 na VM, as mensagens FW-* não aparecem no dmesg (os contadores contam na mesma); para as ver: --log-host"
  fi
}

# --------------------------------- Ações ------------------------------------
case "$ACTION" in
  ativar)
    rp_repor
    for c in "${CADEIAS[@]}"; do cadeia_existe "$c" || ipt -N "$c"; done
    # Esvaziar primeiro a principal (deixa de referir as outras) e depois as restantes
    for c in "${CADEIAS[@]}"; do ipt -F "$c"; done

    # QOS_FW_INTRUSO: contagem por serviço, LOG e DROP
    for spec in "${INTRUSO_CONTAGEM[@]}"; do
      read -r proto porta com <<<"$spec"
      if [ "$porta" = "-" ]; then
        ipt -A "$CH_INTRUSO" -p "$proto" -m comment --comment "$com"
      else
        ipt -A "$CH_INTRUSO" -p "$proto" --dport "$porta" -m comment --comment "$com"
      fi
    done
    ipt -A "$CH_INTRUSO" -m limit --limit "$LOG_LIMIT" --limit-burst "$LOG_BURST" \
        -m comment --comment fwi-log -j LOG --log-prefix "$LOG_PREFIX_INTRUSO"
    ipt -A "$CH_INTRUSO" -m comment --comment fwi-drop -j DROP

    # QOS_FW_SERV: serviços autorizados (ligações novas) e ping limitado
    for spec in "${SERVICOS[@]}"; do
      read -r proto porta com <<<"$spec"
      ipt -A "$CH_SERV" -p "$proto" --dport "$porta" -m conntrack --ctstate NEW \
          -m comment --comment "$com" -j ACCEPT
    done
    ipt -A "$CH_SERV" -p icmp --icmp-type echo-request -m limit --limit "$ICMP_LIMIT" \
        --limit-burst "$ICMP_BURST" -m comment --comment fws-icmp -j ACCEPT
    ipt -A "$CH_SERV" -p icmp --icmp-type echo-request -m limit --limit "$LOG_LIMIT" \
        --limit-burst "$LOG_BURST" -m comment --comment fws-icmp-log -j LOG --log-prefix "$LOG_PREFIX_ICMP"
    ipt -A "$CH_SERV" -p icmp --icmp-type echo-request -m comment --comment fws-icmp-drop -j DROP

    # QOS_FW: estado, intruso, PCs legítimos, resto
    ipt -A "$CH" ! -p icmp -m conntrack --ctstate ESTABLISHED,RELATED \
        -m comment --comment fw-estado -j ACCEPT
    ipt -A "$CH" -p icmp ! --icmp-type echo-request -m conntrack --ctstate ESTABLISHED,RELATED \
        -m comment --comment fw-estado-icmp -j ACCEPT
    ipt -A "$CH" -s "$INTRUSO_IP" -m comment --comment fw-intruso -j "$CH_INTRUSO"
    for ip in "${PCS_LEGIT[@]}"; do
      ipt -A "$CH" -i "$IF_PCS" -s "$ip" -d "$SERVER_IP" -m comment --comment "fw-legit-$ip" -j "$CH_SERV"
    done
    ipt -A "$CH" -m limit --limit "$LOG_LIMIT" --limit-burst "$LOG_BURST" \
        -m comment --comment fw-log -j LOG --log-prefix "$LOG_PREFIX_DROP"
    ipt -A "$CH" -m comment --comment fw-drop -j DROP

    # Salto a partir da FORWARD: exatamente um, na 1.ª posição
    while [ "$(n_saltos)" -gt 1 ]; do ipt -D FORWARD -j "$CH"; done
    if [ "$(n_saltos)" -eq 0 ]; then ipt -I FORWARD 1 -j "$CH"; fi

    if [ "$ANTI_SPOOF" -eq 1 ]; then rp_ativar; fi
    log_host
    if verificar; then
      echo "[OK] firewall ativa em $NODE: PCs legítimos só para $SERVER_IP (5201-5203, sondas 5211-5213/udp, ping $ICMP_LIMIT); intruso $INTRUSO_IP bloqueado"
    else
      echo "[FALHA] a firewall não ficou como esperado em $NODE (ver acima)" >&2
      exit 1
    fi
    ;;

  desativar)
    n="$(remover)"
    rp_repor
    resto="$(ipt -S 2>/dev/null | grep -- "$CH" || true)"
    if [ -n "$resto" ]; then
      echo "[FALHA] ainda há referências a $CH no iptables de $NODE:" >&2
      sed 's/^/  /' <<<"$resto" >&2
      exit 1
    fi
    echo "[OK] firewall desativada em $NODE ($n salto(s) removido(s) da FORWARD, cadeias ${CADEIAS[*]} apagadas)"
    [ "$(politica)" = "ACCEPT" ] || echo "[AVISO] política da FORWARD = $(politica) (não foi alterada por esta VNF)"
    echo "iptables -S FORWARD ($NODE):"
    ipt -S FORWARD | sed 's/^/  /'
    ;;

  zerar)
    for c in "${CADEIAS[@]}"; do if cadeia_existe "$c"; then ipt -Z "$c"; fi; done
    echo "[OK] contadores das cadeias ${CADEIAS[*]} a zero"
    ;;

  estado)
    echo "Data: $(date '+%Y-%m-%d %H:%M:%S')"
    echo
    echo "iptables -S FORWARD ($NODE):"
    ipt -S FORWARD | sed 's/^/  /'
    for c in "${CADEIAS[@]}"; do
      echo
      if cadeia_existe "$c"; then
        echo "iptables -L $c -v -n -x --line-numbers:"
        ipt -L "$c" -v -n -x --line-numbers | sed 's/^/  /'
      else
        echo "cadeia $c: não existe"
      fi
    done
    echo
    rp_mostrar
    log_host
    if [ "$MODE" = "vm" ] && [ "$(cat /proc/sys/net/netfilter/nf_log_all_netns 2>/dev/null || echo 0)" = "1" ]; then
      echo "Últimas mensagens FW-* no dmesg:"
      dmesg 2>/dev/null | grep -E 'FW-(INTRUSO|DROP|ICMP-EXC)' | tail -n 10 | sed 's/^/  /' || true
    fi
    echo
    if [ "$(n_saltos)" -eq 0 ] && ! cadeia_existe "$CH" && ! cadeia_existe "$CH_INTRUSO" && ! cadeia_existe "$CH_SERV"; then
      echo "ESTADO: inativa (sem cadeias ${CADEIAS[*]})"
      exit 3
    fi
    if verificar; then
      echo "ESTADO: ativa"
    else
      echo "ESTADO: incompleta (correr ativar ou desativar)"
      exit 1
    fi
    ;;
esac
