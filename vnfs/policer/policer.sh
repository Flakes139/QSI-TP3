#!/usr/bin/env bash
# =============================================================================
# policer.sh — VNF Policiamento + Escalonamento no R3-Policer (passo 13)
#
# Corre no R3-Policer (via vcmd a partir da VM, ou no terminal do nó). Põe na
# SAÍDA da eth1 do R3 (para o R4) um `tc htb` a ~9,5 Mbit/s, abaixo dos
# 10 Mbit/s do tbf do gargalo (R4 eth1): a fila forma-se aqui, onde se
# controlam as prioridades, e o tbf do R4 fica quase vazio. O R3 só lê o DSCP
# (marcado pelo R2, passo 12) com filtros u32 sobre o campo dsfield; nunca
# olha para IPs nem portas (decisão de arquitetura "Classes").
#
# Estrutura (valores por omissão; parâmetros no topo):
#   qdisc 1: htb (raiz, default 30)
#   └─ classe 1:1   rate 9500kbit ceil 9500kbit                (classe mãe)
#      ├─ 1:10 EF   rate 1mbit    ceil 9500kbit prio 0  -> pfifo limit 20
#      ├─ 1:20 AF41 rate 5300kbit ceil 9500kbit prio 1  -> pfifo limit 40
#      └─ 1:30 BE   rate 3200kbit ceil 9500kbit prio 2  -> pfifo limit 30 (omissão)
#   Filtros u32 (pela ordem de pref), na raiz 1::
#     pref 1  dsfield 0xc0/0xc0 (CS6/CS7: OSPF)      -> 1:10
#     pref 2  dsfield 0xb8/0xfc (EF, DSCP 46)        -> 1:10
#     pref 3  dsfield 0x88/0xfc (AF41, DSCP 34)      -> police rate 5300kbit
#             burst 30k drop (token bucket: o excesso é DESCARTADO) -> 1:20
#     sem filtro: o resto (DSCP 0, ARP, ...)         -> 1:30 (default)
#   A máscara 0xfc ignora os 2 bits ECN (o R2 preserva-os).
#
# Decisões (justificação):
#   - EF com prio 0 e rate garantido pequeno (VoIP 0,1 Mbit/s + sonda
#     ~0,02 Mbit/s cabem com folga em 1 Mbit/s) mas ceil 9,5: o htb serve
#     primeiro a prio mais baixa, por isso o EF passa à frente; fila curta
#     (20 pacotes) porque um pacote de voz atrasado é inútil.
#   - CS6/CS7 (o ospfd marca os seus pacotes com 0xc0) vão para a classe EF:
#     com a fila BE cheia, os hellos do OSPF R3 -> R4 não podem ser
#     descartados, senão a adjacência cai e a rede deixa de encaminhar.
#   - AF41: policer token bucket no filtro, como na proposta. A taxa é
#     5300kbit e não 5mbit porque o police e o htb contam o pacote inteiro
#     (IP + UDP + Ethernet, 1242 B por cada 1200 B de dados do iperf3, +3,5 %):
#     o vídeo de 5 Mbit/s (taxa do iperf3) ocupa ~5,18 Mbit/s no fio, e um
#     police a 5mbit descartaria ~3 % do vídeo legítimo. 5300kbit = contrato
#     de 5 Mbit/s de dados + cabeçalhos + ~2 % de folga; com dados acima do
#     contrato (ex.: video.sh -b 7M) passam ~5,1 Mbit/s de dados. O burst
#     (30k, ~24 pacotes, ~45 ms à taxa do police) absorve as rajadas do
#     iperf3 e do NFQUEUE do R2. O rate da classe é igual ao do police: o
#     vídeo dentro do contrato tem a banda garantida, sem pedir emprestado.
#   - BE: rate = o que sobra (9500 - 1000 - 5300 = 3200 kbit), ceil 9,5 (usa a
#     capacidade que o EF e o AF41 não usam). Folha pfifo com 30 pacotes
#     (~45 kB, ~85 ms a ~4,2 Mbit/s): fila moderada, menor que a do tbf da
#     baseline (~140 kB). NÃO se usa fq_codel por omissão: o fq_codel separa
#     os fluxos e serve primeiro os esparsos, por isso a sonda BE (20 pkt/s)
#     ficaria com RTT quase igual ao da EF e a comparação EF vs BE deixaria de
#     mostrar o efeito das prioridades; além disso, o CoDel (alvo de 5 ms)
#     baixaria também o RTT do bulk, o que mistura dois efeitos (AQM e
#     prioridades) na comparação com a baseline. `--be-fila fq_codel` existe
#     para essa comparação (passo 19).
#   - Classe mãe 1:1 a 9,5 Mbit/s: os filhos partilham-na e nunca passam
#     dela, por isso o tbf do R4 (10 Mbit/s) não chega a formar fila.
#
# Onde corre / como se executa (dois modos, como scripts/bottleneck.sh):
#   a) Modo VM (omissão) — num terminal da VM, FORA dos nós, com a sessão em
#      Start; usa vcmd para correr o tc no R3-Policer:
#          sudo bash /home/core/qsi/vnfs/policer/policer.sh ativar
#          sudo bash /home/core/qsi/vnfs/policer/policer.sh estado
#          sudo bash /home/core/qsi/vnfs/policer/policer.sh desativar
#      (atalhos: ativar.sh, desativar.sh, estado.sh e teste.sh na mesma pasta)
#   b) Modo nó — no terminal do nó R3-Policer no CORE (caminho absoluto):
#          bash /home/core/qsi/vnfs/policer/policer.sh ativar --local
#      Recusa correr noutro nó.
#
# Ações:
#   ativar      apaga a raiz da eth1 (se houver) e cria tudo de novo
#               (idempotente: correr 2 vezes dá a mesma estrutura; os
#               contadores voltam a zero; durante uma fração de segundo a
#               eth1 fica sem escalonador)
#   desativar   apaga o htb da raiz (idempotente); a eth1 volta a noqueue
#   estado      tc -s qdisc / class / filter show dev eth1 (contadores por
#               classe e do police = evidência) e um resumo por classe.
#               Código 0 se ativo e completo, 3 se inativo, 1 se incompleto
#               ou com outra qdisc na raiz
#
# Opções:
#   --local            modo nó (corre o tc diretamente, no nó atual)
#   --sessao DIR       sessão CORE (omissão: o /tmp/pycore.* mais recente)
#   --police TAXA      taxa do policer AF41 e rate da classe AF41 (omissão:
#                      AF41_POLICE_RATE); o rate do BE não muda, por isso
#                      acima de 5300kbit a soma dos rates passa a mãe (o htb
#                      aceita, mas a garantia do BE fica menor)
#   --burst TAM        burst do policer AF41 (omissão: AF41_POLICE_BURST)
#   --be-fila Q        folha da classe BE: pfifo (omissão) ou fq_codel
#   -h | --help        esta ajuda
#
# Código de saída: 0 sucesso, 1 não ficou como esperado, 2 erro de
# utilização ou de ambiente, 3 (só estado) inativo.
# =============================================================================
set -euo pipefail

# ------------------------------- Parâmetros ---------------------------------
NODE="R3-Policer"
IFACE="eth1"                       # saída do R3 para o R4 (sentido PCs -> Servidor)
TOTAL_RATE="9500kbit"              # classe mãe: abaixo dos 10 Mbit/s do tbf do R4
# EF (VoIP, sonda 5211): DSCP 46 -> TOS 0xb8
EF_TOS="0xb8";   EF_RATE="1mbit";      EF_PRIO=0; EF_FILA=20
# AF41 (vídeo, sonda 5212): DSCP 34 -> TOS 0x88; policer token bucket
AF41_TOS="0x88"; AF41_PRIO=1; AF41_FILA=40
AF41_POLICE_RATE="5300kbit"        # contrato de 5 Mbit/s de dados + cabeçalhos (ver acima)
AF41_POLICE_BURST="30k"
# BE (bulk, sonda 5213, ICMP, resto): classe por omissão
BE_RATE="3200kbit";  BE_PRIO=2; BE_FILA=30; BE_QDISC="pfifo"
# Controlo de rede (OSPF marca 0xc0 = CS6): vai para a classe EF
CTRL_TOS="0xc0"; CTRL_MASK="0xc0"
DSCP_MASK="0xfc"                   # ignora os 2 bits ECN
# Identificadores (htb lê os minor em hexadecimal; usados de forma consistente)
H="1"; C_MAE="1"; C_EF="10"; C_AF41="20"; C_BE="30"
# ----------------------------------------------------------------------------

ACAO=""; MODO="vm"; SESS=""
usage() { awk 'NR>2 && /^# =+$/ {exit} NR>2 {sub(/^# ?/, ""); print}' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    ativar|desativar|estado) ACAO="$1"; shift ;;
    --local)   MODO="local"; shift ;;
    --sessao)  SESS="${2:?falta o diretório da sessão}"; shift 2 ;;
    --police)  AF41_POLICE_RATE="${2:?falta a taxa}"; shift 2 ;;
    --burst)   AF41_POLICE_BURST="${2:?falta o burst}"; shift 2 ;;
    --be-fila) BE_QDISC="${2:?falta a qdisc}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Opção desconhecida: $1 (ver --help)" >&2; exit 2 ;;
  esac
done
[ -n "$ACAO" ] || { echo "Falta a ação: ativar | desativar | estado (ver --help)" >&2; exit 2; }
case "$BE_QDISC" in pfifo|fq_codel) ;; *) echo "--be-fila tem de ser pfifo ou fq_codel" >&2; exit 2 ;; esac
[ "$EUID" -eq 0 ] || { echo "É preciso root: sudo bash $0 ... (no terminal do nó já se é root)" >&2; exit 2; }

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
no ip link show dev "$IFACE" >/dev/null 2>&1 || { echo "Interface $IFACE não existe no $NODE" >&2; exit 2; }

qdiscs()   { no tc qdisc show dev "$IFACE" 2>/dev/null || true; }
tem_htb()  { grep -Eq "^qdisc htb $H: root" <<<"$(qdiscs)"; }
n_classes() { no tc class show dev "$IFACE" 2>/dev/null | grep -c '^class htb' || true; }
n_filtros() { no tc filter show dev "$IFACE" 2>/dev/null | grep -c 'flowid' || true; }
tem_police() { no tc filter show dev "$IFACE" 2>/dev/null | grep -q 'police'; }
completo() { tem_htb && [ "$(n_classes)" -eq 4 ] && [ "$(n_filtros)" -eq 3 ] && tem_police; }

# Resumo por classe a partir de `tc -s class show` (pacotes, bytes, descartes)
resumo_classes() {
  no tc -s class show dev "$IFACE" 2>/dev/null | awk -v ef="$H:$C_EF" -v af="$H:$C_AF41" -v be="$H:$C_BE" -v m="$H:$C_MAE" '
    /^class htb/ { c = $3 }
    /^ *Sent / && c != "" {
      n = (c == ef ? "EF  " : c == af ? "AF41" : c == be ? "BE  " : c == m ? "mãe " : "?   ")
      d = $7; gsub(/,/, "", d)
      printf "  %s %-5s %10s pacotes %12s bytes  descartados %s  overlimits %s\n", n, c, $4, $2, d, $9
      c = ""
    }'
}

apagar_raiz() { no tc qdisc del dev "$IFACE" root 2>/dev/null || true; }

case "$ACAO" in
  ativar)
    # recomeçar do zero: a estrutura fica sempre igual (idempotente)
    apagar_raiz
    no tc qdisc add dev "$IFACE" root handle "$H:" htb default "$C_BE"
    no tc class add dev "$IFACE" parent "$H:" classid "$H:$C_MAE" htb rate "$TOTAL_RATE" ceil "$TOTAL_RATE"
    no tc class add dev "$IFACE" parent "$H:$C_MAE" classid "$H:$C_EF" htb \
      rate "$EF_RATE" ceil "$TOTAL_RATE" prio "$EF_PRIO"
    no tc class add dev "$IFACE" parent "$H:$C_MAE" classid "$H:$C_AF41" htb \
      rate "$AF41_POLICE_RATE" ceil "$TOTAL_RATE" prio "$AF41_PRIO"
    no tc class add dev "$IFACE" parent "$H:$C_MAE" classid "$H:$C_BE" htb \
      rate "$BE_RATE" ceil "$TOTAL_RATE" prio "$BE_PRIO"
    no tc qdisc add dev "$IFACE" parent "$H:$C_EF" handle "$C_EF:" pfifo limit "$EF_FILA"
    no tc qdisc add dev "$IFACE" parent "$H:$C_AF41" handle "$C_AF41:" pfifo limit "$AF41_FILA"
    if [ "$BE_QDISC" = "fq_codel" ]; then
      no tc qdisc add dev "$IFACE" parent "$H:$C_BE" handle "$C_BE:" fq_codel
    else
      no tc qdisc add dev "$IFACE" parent "$H:$C_BE" handle "$C_BE:" pfifo limit "$BE_FILA"
    fi
    no tc filter add dev "$IFACE" parent "$H:" protocol ip prio 1 u32 \
      match ip dsfield "$CTRL_TOS" "$CTRL_MASK" flowid "$H:$C_EF"
    no tc filter add dev "$IFACE" parent "$H:" protocol ip prio 2 u32 \
      match ip dsfield "$EF_TOS" "$DSCP_MASK" flowid "$H:$C_EF"
    no tc filter add dev "$IFACE" parent "$H:" protocol ip prio 3 u32 \
      match ip dsfield "$AF41_TOS" "$DSCP_MASK" \
      police rate "$AF41_POLICE_RATE" burst "$AF41_POLICE_BURST" drop flowid "$H:$C_AF41"
    if completo; then
      echo "[OK] policer/escalonador ativo no $NODE $IFACE: htb $TOTAL_RATE; EF $EF_RATE prio $EF_PRIO;" \
           "AF41 police $AF41_POLICE_RATE burst $AF41_POLICE_BURST; BE $BE_RATE ($BE_QDISC)"
    else
      echo "[FALHA] a estrutura não ficou completa no $NODE $IFACE (classes: $(n_classes)/4, filtros: $(n_filtros)/3)" >&2
      no tc qdisc show dev "$IFACE" >&2 || true
      exit 1
    fi
    ;;

  desativar)
    if tem_htb; then
      apagar_raiz
      echo "[OK] policer/escalonador removido do $NODE $IFACE"
    else
      echo "[OK] não havia htb na raiz do $NODE $IFACE (nada a remover)"
    fi
    if tem_htb; then echo "[FALHA] o htb continua na raiz" >&2; exit 1; fi
    echo "tc qdisc show dev $IFACE ($NODE):"
    qdiscs | sed 's/^/  /'
    ;;

  estado)
    echo "== tc -s qdisc show dev $IFACE ($NODE)"
    no tc -s qdisc show dev "$IFACE" 2>&1 | sed 's/^/  /' || true
    echo "== tc -s class show dev $IFACE"
    no tc -s class show dev "$IFACE" 2>&1 | sed 's/^/  /' || true
    echo "== tc -s filter show dev $IFACE"
    no tc -s filter show dev "$IFACE" 2>&1 | sed 's/^/  /' || true
    echo "== Resumo por classe"
    resumo_classes
    if completo; then echo "ESTADO: ativo"; exit 0; fi
    if ! tem_htb && ! grep -Eq '^qdisc (htb|hfsc|prio|cbq|drr|ets|tbf|netem)' <<<"$(qdiscs)"; then
      echo "ESTADO: inativo"; exit 3
    fi
    echo "ESTADO: incompleto ou com outra qdisc na raiz (correr ativar ou desativar)"; exit 1
    ;;
esac
