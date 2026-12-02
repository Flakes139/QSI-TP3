#!/usr/bin/env bash
# =============================================================================
# T12_firewall.sh — VNF Controlo de Acesso no R1-Firewall, teste isolado (passo 11)
#
# O que testa (vnfs/firewall/firewall.sh, modo VM):
#   1) ativar 2 vezes: código 0 nas duas, `iptables -S` igual depois de cada
#      uma (sem duplicados), 1 só salto FORWARD -> QOS_FW, as 3 cadeias com o
#      número de regras esperado, política FORWARD ACCEPT, `estado` com código 0;
#   2) PCs legítimos com a firewall: ping ao Servidor sem perda; VoIP, vídeo e
#      bulk (iperf3 curtos, DUR_IPERF s) com o débito esperado; bulk -R (retorno
#      pela regra ESTABLISHED,RELATED); as 3 sondas de RTT (5211-5213/udp)
#      respondem; contadores das regras de aceitação a subir;
#   3) PCs legítimos bloqueados em 22/tcp e 80/tcp (intruso.sh --portas 22,80
#      --firewall em cada PC) com a regra fw-drop a subir; excesso de ping
#      (ping -i 0.01) descartado pelo limite de 10/s (regra fws-icmp-drop);
#   4) PC-Intruso bloqueado em tudo (intruso.sh --firewall: 22, 80, 5201-5203
#      tcp, 5201/5202/5211 udp, ping), com os contadores da cadeia
#      QOS_FW_INTRUSO a subir (descartes e cada serviço tentado);
#   5) scripts/check_connectivity.sh --firewall sem FALHA;
#   6) estado gravado (evidência: regras com contadores);
#   7) --anti-spoofing: rp_filter=1 no R1, ping legítimo continua a passar, e
#      um ativar sem a opção repõe o rp_filter anterior;
#   8) desativar (2 vezes, idempotente): tabela filter igual à inicial, sem
#      cadeias QOS_FW*, `estado` com código 3, e o intruso volta a passar.
# A firewall é desativada no fim, também em caso de erro ou Ctrl+C (trap).
# Pré-condições: sessão CORE em Start (~40 s, OSPF). Se a firewall estiver
#   ativa no início, é desativada primeiro (o teste parte do estado sem VNF).
# Duração: ~2,5 min (as tentativas bloqueadas esperam o timeout de 3 s).
# Como se executa (VM, fora dos nós):
#   sudo bash /home/core/qsi/testes/T12_firewall.sh
#   sudo bash /home/core/qsi/testes/correr_todos.sh T12
# Saída: experiments/testes/<data>/T12.txt e T12/ (saídas da firewall, iptables
#   antes/depois, JSON do iperf3, sondas, intruso, check_connectivity, estado).
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ------------------------- Critérios de aceitação ---------------------------
FW="$REPO_ROOT/vnfs/firewall/firewall.sh"
INTRUSO_SH="$REPO_ROOT/traffic/intruso.sh"
CADEIAS=(QOS_FW QOS_FW_INTRUSO QOS_FW_SERV)
declare -A N_REGRAS=([QOS_FW]=8 [QOS_FW_INTRUSO]=8 [QOS_FW_SERV]=9)
PCS_LEGIT=("$NO_VOIP" "$NO_VIDEO" "$NO_BULK")
PING_N=5; PING_PERDA_MAX=0              # ping legítimo (5/s, abaixo do limite de 10/s)
DUR_IPERF=5                             # s de cada iperf3 curto
VOIP_MIN=0.09; VOIP_MAX=0.11            # Mbit/s
VIDEO_MIN=4.6; VIDEO_MAX=5.2            # Mbit/s
BULK_MIN=5                              # Mbit/s (tbf de 10 Mbit/s: ~9,5)
BULK_R_MIN=5                            # Mbit/s no sentido Servidor -> PC (-R)
UDP_PERDA_MAX=1.0                       # % no VoIP e no vídeo
SONDA_T=3; SONDA_PERDA_MAX=1.0          # s e % das sondas de RTT
PORTAS_NAO_AUT="22,80"                  # serviços não autorizados para os PCs legítimos
FLOOD_N=100; FLOOD_INT=0.01             # excesso de ping: 100 pings a 100/s
FLOOD_PERDA_MIN=30                      # % (limite 10/s, rajada 20: passam ~30 de 100)
INTRUSO_UDP="5201,5202,5211"            # portas UDP da rajada do intruso
INTRUSO_DROP_MIN=10                     # pacotes descartados na regra fwi-drop
INTRUSO_CONTADORES=(fwi-ssh fwi-http fwi-iperf-tcp fwi-iperf-udp fwi-sondas-udp fwi-icmp)
LEGIT_CONTADORES=(fw-estado fws-voip-udp fws-voip-tcp fws-video-udp fws-video-tcp fws-bulk-tcp fws-sondas-udp fws-icmp)
# ----------------------------------------------------------------------------

iniciar_teste T12 "VNF Controlo de Acesso no R1-Firewall" \
  "$NO_SERVIDOR" "$NO_VOIP" "$NO_VIDEO" "$NO_BULK" "$NO_INTRUSO" "$NO_FW" "$NO_GARGALO"
[ -f "$FW" ] || erro_ambiente "não existe $FW"

fw() { bash "$FW" "$@" --sessao "$SESS" </dev/null; }
filtro() { no "$NO_FW" iptables -w -S </dev/null 2>&1 || true; }
contadores() { no "$NO_FW" iptables-save -c -t filter </dev/null 2>/dev/null || true; }
# pacotes da regra com o comentário $2 no dump $1 do iptables-save -c ("[pkts:bytes] -A ...")
pkts() {
  awk -v c="$2" '$0 ~ ("--comment \"?" c "\"?( |$)") { v=$1; gsub(/^\[|:.*$/, "", v); print v; f=1; exit }
                 END { if (!f) print "" }' <<<"$1"
}
delta() { awk -v a="$1" -v b="$2" 'BEGIN { if (a == "" || b == "") print ""; else print b - a }'; }
perda_ping() { grep -Eo '[0-9.]+% packet loss' <<<"$1" | head -1 | grep -Eo '^[0-9.]+' || true; }
rp_all() { no "$NO_FW" cat /proc/sys/net/ipv4/conf/all/rp_filter </dev/null 2>/dev/null || echo "?"; }

ao_sair "bash '$FW' desativar --sessao '$SESS'"

garantir_conectividade
garantir_tbf
garantir_servidor

secao "0) Estado inicial (sem firewall)"
fw desativar >"$T_DIR/desativar_inicial.txt" 2>&1 || erro_ambiente "firewall.sh desativar falhou no início (ver $T_DIR/desativar_inicial.txt)"
FILTRO_ANTES="$(filtro)"
echo "$FILTRO_ANTES" >"$T_DIR/iptables_antes.txt"
RP_ANTES="$(rp_all)"
info "tabela filter do R1 sem a firewall gravada em iptables_antes.txt; rp_filter (all) = $RP_ANTES"

secao "1) ativar 2 vezes (idempotente)"
rc=0; fw ativar >"$T_DIR/ativar1.txt" 2>&1 || rc=$?
sed 's/^/  /' "$T_DIR/ativar1.txt"
verificar "1.º ativar com código 0 (foi $rc)" test "$rc" -eq 0
S1="$(filtro)"; echo "$S1" >"$T_DIR/iptables_ativa1.txt"
rc=0; fw ativar >"$T_DIR/ativar2.txt" 2>&1 || rc=$?
verificar "2.º ativar com código 0 (foi $rc)" test "$rc" -eq 0
S2="$(filtro)"; echo "$S2" >"$T_DIR/iptables_ativa2.txt"
verificar "iptables -S igual depois do 1.º e do 2.º ativar" test "$S1" = "$S2"
verificar "sem linhas duplicadas no iptables -S" test -z "$(sort <<<"$S2" | uniq -d)"
verificar_num "saltos FORWARD -> QOS_FW" "$(grep -Ec -- '^-A FORWARD -j QOS_FW$' <<<"$S2" || true)" entre 1 1
for c in "${CADEIAS[@]}"; do
  verificar_num "regras na cadeia $c" "$(grep -Ec -- "^-A $c " <<<"$S2" || true)" entre "${N_REGRAS[$c]}" "${N_REGRAS[$c]}"
done
verificar "política FORWARD continua ACCEPT" contem '^-P FORWARD ACCEPT$' "$T_DIR/iptables_ativa2.txt"
rc=0; fw estado >"$T_DIR/estado_ativa.txt" 2>&1 || rc=$?
verificar "estado com código 0 (firewall ativa) (foi $rc)" test "$rc" -eq 0

secao "2) PCs legítimos: ping, iperf3, bulk -R e sondas"
C0="$(contadores)"
for pc in "${PCS_LEGIT[@]}"; do
  out="$(no "$pc" ping -n -c "$PING_N" -i 0.2 -W 2 "$SERVER_IP" </dev/null 2>&1 || true)"
  echo "$out" >"$T_DIR/ping_$pc.txt"
  verificar_num "$pc: perda do ping a $SERVER_IP (%)" "$(perda_ping "$out")" "<=" "$PING_PERDA_MAX"
done
declare -A NO_CLASSE=([voip]="$NO_VOIP" [video]="$NO_VIDEO" [bulk]="$NO_BULK")
for c in voip video bulk; do
  rc=0
  no "${NO_CLASSE[$c]}" bash "$REPO_ROOT/traffic/$c.sh" -t "$DUR_IPERF" -o "$T_DIR/$c.json" \
     </dev/null >"$T_DIR/$c.log" 2>&1 || rc=$?
  verificar "$c: iperf3 com código 0 (foi $rc)" test "$rc" -eq 0
  eval "$(metricas iperf "$T_DIR/$c.json" C_)"
  verificar "$c: JSON sem erro${C_ERRO:+ ($C_ERRO)}" test -z "$C_ERRO"
  case "$c" in
    voip)  verificar_num "voip: débito (Mbit/s)" "$C_DEBITO" entre "$VOIP_MIN" "$VOIP_MAX"
           verificar_num "voip: perda (%)" "$C_PERDA" "<=" "$UDP_PERDA_MAX" ;;
    video) verificar_num "video: débito (Mbit/s)" "$C_DEBITO" entre "$VIDEO_MIN" "$VIDEO_MAX"
           verificar_num "video: perda (%)" "$C_PERDA" "<=" "$UDP_PERDA_MAX" ;;
    bulk)  verificar_num "bulk: débito recebido (Mbit/s)" "$C_DEBITO" ">=" "$BULK_MIN" ;;
  esac
done
rc=0
no "$NO_BULK" iperf3 -c "$SERVER_IP" -p 5203 -t 3 -R -J </dev/null >"$T_DIR/bulk_R.json" 2>"$T_DIR/bulk_R.log" || rc=$?
verificar "bulk -R (Servidor -> PC-Bulk): iperf3 com código 0 (foi $rc)" test "$rc" -eq 0
eval "$(metricas iperf "$T_DIR/bulk_R.json" R_)"
verificar_num "bulk -R: débito recebido no PC (Mbit/s)" "$R_DEBITO" ">=" "$BULK_R_MIN"
declare -A SONDA_NO=([ef]="$NO_VOIP" [af41]="$NO_VIDEO" [be]="$NO_BULK")
declare -A PID=()
for s in ef af41 be; do
  no "${SONDA_NO[$s]}" python3 "$RTT_PROBE" cliente --classe "$s" -s "$SERVER_IP" -t "$SONDA_T" \
     --json "$T_DIR/rtt_$s.json" </dev/null >/dev/null 2>"$T_DIR/rtt_$s.log" &
  PID[$s]=$!
done
for s in ef af41 be; do
  rc=0; wait "${PID[$s]}" || rc=$?
  verificar "sonda $s: código 0 (foi $rc)" test "$rc" -eq 0
  eval "$(metricas sonda "$T_DIR/rtt_$s.json" S_)"
  verificar_num "sonda $s: perda (%)" "$S_PERDA" "<=" "$SONDA_PERDA_MAX"
done
C1="$(contadores)"
echo "$C1" >"$T_DIR/contadores_legitimos.txt"
for r in "${LEGIT_CONTADORES[@]}"; do
  verificar_num "regra $r: pacotes aceites durante o passo 2" "$(delta "$(pkts "$C0" "$r")" "$(pkts "$C1" "$r")")" ">=" 1
done

secao "3) PCs legítimos bloqueados em $PORTAS_NAO_AUT/tcp e excesso de ping"
C0="$(contadores)"
for pc in "${PCS_LEGIT[@]}"; do
  rc=0
  no "$pc" bash "$INTRUSO_SH" --portas "$PORTAS_NAO_AUT" --sem-udp --sem-ping --firewall -s "$SERVER_IP" \
     </dev/null >"$T_DIR/nao_autorizado_$pc.txt" 2>&1 || rc=$?
  sed 's/^/  /' "$T_DIR/nao_autorizado_$pc.txt" | grep -E '\[(OK|FALHA)\]' || true
  verificar "$pc: $PORTAS_NAO_AUT/tcp bloqueadas (intruso.sh --firewall com código 0, foi $rc)" test "$rc" -eq 0
  eval "$(metricas intruso "$T_DIR/nao_autorizado_$pc.txt" I_)"
  verificar_num "$pc: tentativas não autorizadas que passaram" "$I_PASSARAM" entre 0 0
done
C1="$(contadores)"
N_PORTAS=$(awk -F, '{print NF}' <<<"$PORTAS_NAO_AUT")
verificar_num "regra fw-drop: pacotes descartados dos PCs legítimos" \
  "$(delta "$(pkts "$C0" fw-drop)" "$(pkts "$C1" fw-drop)")" ">=" $(( ${#PCS_LEGIT[@]} * N_PORTAS ))
out="$(no "$NO_VOIP" ping -n -q -c "$FLOOD_N" -i "$FLOOD_INT" -W 1 "$SERVER_IP" </dev/null 2>&1 || true)"
echo "$out" >"$T_DIR/ping_excesso.txt"
verificar_num "PC-VoIP: perda com $FLOOD_N pings a $FLOOD_INT s (limite 10/s) (%)" "$(perda_ping "$out")" ">=" "$FLOOD_PERDA_MIN"
C2="$(contadores)"
verificar_num "regra fws-icmp-drop: pings em excesso descartados" \
  "$(delta "$(pkts "$C1" fws-icmp-drop)" "$(pkts "$C2" fws-icmp-drop)")" ">=" 1
sleep 3   # o balde do limite de ping volta a encher (10/s, rajada 20)

secao "4) PC-Intruso bloqueado em tudo"
C0="$(contadores)"
rc=0
no "$NO_INTRUSO" bash "$INTRUSO_SH" --firewall --udp "$INTRUSO_UDP" -s "$SERVER_IP" \
   </dev/null >"$T_DIR/intruso.txt" 2>&1 || rc=$?
sed 's/^/  /' "$T_DIR/intruso.txt"
verificar "intruso.sh --firewall com código 0 (foi $rc)" test "$rc" -eq 0
eval "$(metricas intruso "$T_DIR/intruso.txt" I_)"
verificar_num "intruso: tentativas que passaram" "$I_PASSARAM" entre 0 0
C1="$(contadores)"
echo "$C1" >"$T_DIR/contadores_intruso.txt"
verificar_num "regra fwi-drop: pacotes do intruso descartados" \
  "$(delta "$(pkts "$C0" fwi-drop)" "$(pkts "$C1" fwi-drop)")" ">=" "$INTRUSO_DROP_MIN"
for r in "${INTRUSO_CONTADORES[@]}"; do
  verificar_num "regra $r: tentativas do intruso identificadas" "$(delta "$(pkts "$C0" "$r")" "$(pkts "$C1" "$r")")" ">=" 1
done
for r in fws-voip-udp fws-voip-tcp fws-video-udp fws-video-tcp fws-bulk-tcp fws-sondas-udp fws-icmp; do
  verificar_num "regra $r: nada do intruso aceite" "$(delta "$(pkts "$C0" "$r")" "$(pkts "$C1" "$r")")" entre 0 0
done

secao "5) check_connectivity.sh --firewall"
rc=0
bash "$CHECK_CONN" --firewall --no-save --sessao "$SESS" </dev/null >"$T_DIR/check_firewall.txt" 2>&1 || rc=$?
grep -E '\[FALHA\]|=== Resumo' "$T_DIR/check_firewall.txt" | sed 's/^/  /' || true
verificar "check_connectivity.sh --firewall com código 0 (foi $rc)" test "$rc" -eq 0
verificar "check_connectivity.sh --firewall com 0 FALHA" contem '=== Resumo: [0-9]+ OK, 0 FALHA' "$T_DIR/check_firewall.txt"

secao "6) estado (evidência: regras com contadores)"
rc=0; fw estado >"$T_DIR/estado.txt" 2>&1 || rc=$?
sed 's/^/  /' "$T_DIR/estado.txt"
verificar "estado com código 0 (foi $rc)" test "$rc" -eq 0
if [ "$(cat /proc/sys/net/netfilter/nf_log_all_netns 2>/dev/null || echo 0)" = "1" ]; then
  n_log=$(dmesg 2>/dev/null | grep -c 'FW-INTRUSO ' || true)
  info "nf_log_all_netns=1: $n_log mensagem(ns) FW-INTRUSO no dmesg"
else
  info "nf_log_all_netns=0 na VM: o LOG das namespaces não aparece no dmesg (os contadores acima são a evidência; ver --log-host)"
fi

secao "7) --anti-spoofing"
rc=0; fw ativar --anti-spoofing >"$T_DIR/ativar_antispoofing.txt" 2>&1 || rc=$?
verificar "ativar --anti-spoofing com código 0 (foi $rc)" test "$rc" -eq 0
verificar "rp_filter (all) = 1 no R1 com --anti-spoofing (é $(rp_all))" test "$(rp_all)" = "1"
out="$(no "$NO_VOIP" ping -n -c 3 -i 0.2 -W 2 "$SERVER_IP" </dev/null 2>&1 || true)"
verificar_num "PC-VoIP: perda do ping com anti-spoofing (%)" "$(perda_ping "$out")" "<=" "$PING_PERDA_MAX"
rc=0; fw ativar >"$T_DIR/ativar3.txt" 2>&1 || rc=$?
verificar "ativar sem --anti-spoofing com código 0 (foi $rc)" test "$rc" -eq 0
verificar "rp_filter (all) reposto ($RP_ANTES; é $(rp_all))" test "$(rp_all)" = "$RP_ANTES"

secao "8) desativar (2 vezes) e reposição"
rc=0; fw desativar >"$T_DIR/desativar1.txt" 2>&1 || rc=$?
sed 's/^/  /' "$T_DIR/desativar1.txt"
verificar "1.º desativar com código 0 (foi $rc)" test "$rc" -eq 0
rc=0; fw desativar >"$T_DIR/desativar2.txt" 2>&1 || rc=$?
verificar "2.º desativar com código 0 (foi $rc)" test "$rc" -eq 0
FILTRO_DEPOIS="$(filtro)"
echo "$FILTRO_DEPOIS" >"$T_DIR/iptables_depois.txt"
verificar "tabela filter do R1 igual à inicial" test "$FILTRO_ANTES" = "$FILTRO_DEPOIS"
verificar "sem cadeias QOS_FW* no R1" bash -c "! grep -q QOS_FW '$T_DIR/iptables_depois.txt'"
rc=0; fw estado >"$T_DIR/estado_inativa.txt" 2>&1 || rc=$?
verificar "estado com código 3 (inativa) (foi $rc)" test "$rc" -eq 3
verificar "rp_filter (all) igual ao inicial ($RP_ANTES; é $(rp_all))" test "$(rp_all)" = "$RP_ANTES"
out="$(no "$NO_INTRUSO" ping -n -c 3 -i 0.2 -W 2 "$SERVER_IP" </dev/null 2>&1 || true)"
echo "$out" >"$T_DIR/ping_intruso_depois.txt"
verificar_num "PC-Intruso volta a chegar ao Servidor: perda do ping (%)" "$(perda_ping "$out")" "<=" 34
rc=0
no "$NO_INTRUSO" bash "$INTRUSO_SH" --portas 80 --sem-udp --sem-ping -s "$SERVER_IP" \
   </dev/null >"$T_DIR/intruso_depois.txt" 2>&1 || rc=$?
eval "$(metricas intruso "$T_DIR/intruso_depois.txt" I_)"
verificar_num "PC-Intruso: 80/tcp volta a chegar ao Servidor (tentativas que passaram)" "$I_PASSARAM" entre 1 1

terminar
