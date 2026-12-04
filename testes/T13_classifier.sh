#!/usr/bin/env bash
# =============================================================================
# T13_classifier.sh — VNF Classificação no R2-Classifier (passo 12)
#
# Corre a MESMA carga (VoIP + vídeo + 3 sondas + ping, depois bulk) em três
# cenários e vê no R3 (verificar_dscp.py) com que DSCP cada serviço chega:
#   0) sem classificador     -> tudo BE (referência)
#   1) classificador, bytes  -> udp/5201 EF, 5202 AF41, tcp/5203 BE, sondas
#                               5211 EF, 5212 AF41, 5213 BE, icmp BE
#   2) pacotes pré-marcados  -> o R2 corrige a marca e mantém o ECN
#   3) classificador, scapy  -> as mesmas marcas (se o Scapy estiver instalado)
#   4) desativar             -> mangle igual à inicial, tudo BE outra vez
# Em cada cenário com carga grava uma linha em T13/comparacao.csv (RTT da
# sonda EF, perdas, tempo no Python por pacote): é a base dos gráficos da
# sobrecarga. O classificador é desativado no fim, também em caso de erro.
#
# Pré-condições: sessão CORE em Start (~40 s); NetfilterQueue instalada na VM
#   (sem ela: ERRO DE AMBIENTE). Duração: ~1,5 min.
# Como se executa (VM, fora dos nós):
#   sudo bash /home/core/qsi/testes/correr_todos.sh T13
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

CLS="$REPO_ROOT/vnfs/classifier/classifier.sh"
VERIF="$REPO_ROOT/vnfs/classifier/verificar_dscp.py"
DUR=6                                   # s de cada iperf3
SONDA_T=6                               # s de cada sonda
PERDA_MAX=1.0                           # % (VoIP, vídeo, sondas)
BULK_MIN=5                              # Mbit/s (gargalo de 10 Mbit/s)
PRE_N=20                                # datagramas pré-marcados por porta
declare -A ESPERADO=([udp/5201]=EF [udp/5202]=AF41 [tcp/5203]=BE [udp/5211]=EF
                     [udp/5212]=AF41 [udp/5213]=BE [icmp]=BE)

iniciar_teste T13 "VNF Classificação no R2-Classifier" \
  "$NO_SERVIDOR" "$NO_VOIP" "$NO_VIDEO" "$NO_BULK" "$NO_CLS" "$NO_POL" "$NO_GARGALO"
no "$NO_CLS" python3 -c 'import netfilterqueue' </dev/null >/dev/null 2>&1 || \
  erro_ambiente "falta a NetfilterQueue na VM (ver README: sudo pip3 install NetfilterQueue)"

cls() { bash "$CLS" "$@" --sessao "$SESS" </dev/null; }
mangle() { no "$NO_CLS" iptables -w -t mangle -S </dev/null 2>&1 || true; }

# captura no R3 em background; espera que esteja pronta
captura() {
  no "$NO_POL" python3 "$VERIF" capturar -i eth0 -t "$2" --json "$T_DIR/$1.json" \
     </dev/null >/dev/null 2>"$T_DIR/$1.log" &
  CAP_PID=$!
  for _ in $(seq 1 25); do grep -q 'captura pronta' "$T_DIR/$1.log" 2>/dev/null && return 0; sleep 0.2; done
  falha "captura $1 não ficou pronta no R3"
}
marca() {   # marca CAPTURA SERVIÇO DSCP [mínimo de pacotes]
  eval "$(metricas dscp "$T_DIR/$1.json" "$2" "$3" M_)"
  verificar_num "$1: $2 pacotes no R3" "$M_PACOTES" ">=" "${4:-1}"
  verificar_num "$1: $2 com DSCP diferente de $3 (marcas: ${M_MARCAS:-nenhuma})" "$M_ERRADOS" entre 0 0
}
sonda() {   # sonda CLASSE NÓ NOME
  no "$2" python3 "$RTT_PROBE" cliente --classe "$1" -s "$SERVER_IP" -t "$SONDA_T" \
     --json "$T_DIR/$3.json" </dev/null >/dev/null 2>"$T_DIR/$3.log"
}

# carga CENARIO MOTOR: a mesma carga em todos os cenários; MOTOR "-" = sem classificador
echo "cenario,motor,ef_p50_ms,ef_p95_ms,ef_jitter_ms,voip_perda_pct,video_perda_pct,bulk_mbps,pacotes,tempo_media_us,tempo_p95_us" \
  >"$T_DIR/comparacao.csv"
carga() {
  local c="$1" m="$2" s k rc
  captura "cap_$c" $((2 * DUR + 8))
  declare -A P=()
  no "$NO_VOIP" bash "$REPO_ROOT/traffic/voip.sh" -t "$DUR" -o "$T_DIR/${c}_voip.json" </dev/null >/dev/null 2>&1 & P[voip]=$!
  no "$NO_VIDEO" bash "$REPO_ROOT/traffic/video.sh" -t "$DUR" -o "$T_DIR/${c}_video.json" </dev/null >/dev/null 2>&1 & P[video]=$!
  sonda ef "$NO_VOIP" "${c}_ef" & P[ef]=$!
  sonda af41 "$NO_VIDEO" "${c}_af41" & P[af41]=$!
  sonda be "$NO_BULK" "${c}_be" & P[be]=$!
  no "$NO_BULK" ping -n -c 5 -i 0.2 -W 2 "$SERVER_IP" </dev/null >/dev/null 2>&1 & P[ping]=$!
  for k in voip video ef af41 be ping; do
    rc=0; wait "${P[$k]}" || rc=$?
    verificar "$c: $k com código 0 (foi $rc)" test "$rc" -eq 0
  done
  rc=0; no "$NO_BULK" bash "$REPO_ROOT/traffic/bulk.sh" -t "$DUR" -o "$T_DIR/${c}_bulk.json" </dev/null >/dev/null 2>&1 || rc=$?
  verificar "$c: bulk com código 0 (foi $rc)" test "$rc" -eq 0
  wait "$CAP_PID" || true
  for s in "${!ESPERADO[@]}"; do
    if [ "$m" = "-" ]; then marca "cap_$c" "$s" BE; else marca "cap_$c" "$s" "${ESPERADO[$s]}"; fi
  done
  eval "$(metricas iperf "$T_DIR/${c}_voip.json" V_)"
  eval "$(metricas iperf "$T_DIR/${c}_video.json" D_)"
  eval "$(metricas iperf "$T_DIR/${c}_bulk.json" B_)"
  eval "$(metricas sonda "$T_DIR/${c}_ef.json" S_)"
  verificar_num "$c: perda VoIP (%)" "$V_PERDA" "<=" "$PERDA_MAX"
  verificar_num "$c: perda vídeo (%)" "$D_PERDA" "<=" "$PERDA_MAX"
  verificar_num "$c: débito bulk (Mbit/s)" "$B_DEBITO" ">=" "$BULK_MIN"
  verificar_num "$c: perda sonda EF (%)" "$S_PERDA" "<=" "$PERDA_MAX"
  E_TOTAL=""; E_MEDIA_US=""; E_P95_US=""
  if [ "$m" != "-" ]; then
    sleep 1.2                                   # as estatísticas são reescritas a cada segundo
    no "$NO_CLS" cat "/tmp/qsi-cls/$NO_CLS.json" </dev/null >"$T_DIR/${c}_classificador.json" 2>/dev/null || true
    eval "$(metricas classificador "$T_DIR/${c}_classificador.json" E_)"
    verificar "$c: motor nas estatísticas é $m (é '${E_MOTOR:-?}')" test "$E_MOTOR" = "$m"
    verificar_num "$c: pacotes EF / AF41 / BE no classificador" "$(( ${E_EF:-0} > 0 && ${E_AF41:-0} > 0 && ${E_BE:-0} > 0 ))" entre 1 1
    verificar_num "$c: erros no classificador" "$E_ERROS" entre 0 0
  fi
  info "$c: sonda EF p50 ${S_P50:-?} ms, p95 ${S_P95:-?} ms; tempo no Python por pacote: média ${E_MEDIA_US:--} µs, p95 ${E_P95_US:--} µs"
  echo "$c,$m,$S_P50,$S_P95,$S_JITTER,$V_PERDA,$D_PERDA,$B_DEBITO,$E_TOTAL,$E_MEDIA_US,$E_P95_US" >>"$T_DIR/comparacao.csv"
}

ao_sair "bash '$CLS' desativar --sessao '$SESS'"
garantir_conectividade
garantir_tbf
garantir_servidor

secao "0) Sem classificador: tudo chega como BE"
cls desativar >"$T_DIR/desativar_inicial.txt" 2>&1 || erro_ambiente "classifier.sh desativar falhou no início"
MANGLE_ANTES="$(mangle)"
carga sem_vnf -

secao "1) Classificador com o motor bytes"
rc=0; cls ativar >"$T_DIR/ativar_bytes.txt" 2>&1 || rc=$?
sed 's/^/  /' "$T_DIR/ativar_bytes.txt"
verificar "ativar com código 0 (foi $rc)" test "$rc" -eq 0
mangle >"$T_DIR/mangle_ativa.txt"
verificar "regra NFQUEUE --queue-bypass na mangle do R2" contem '^-A FORWARD -i eth0 .*-j NFQUEUE --queue-num 0 --queue-bypass' "$T_DIR/mangle_ativa.txt"
rc=0; cls estado >"$T_DIR/estado_ativa.txt" 2>&1 || rc=$?
verificar "estado com código 0 (foi $rc)" test "$rc" -eq 0
carga bytes bytes

secao "2) Pacotes pré-marcados: o R2 corrige a marca e mantém o ECN"
captura cap_premarcados 6
no "$NO_VOIP" python3 "$VERIF" enviar -p 5212 --tos 0xBA -n "$PRE_N" </dev/null >/dev/null || true   # EF+ECN 2 -> AF41
no "$NO_VOIP" python3 "$VERIF" enviar -p 5213 --tos 0xB8 -n "$PRE_N" </dev/null >/dev/null || true   # EF -> BE
no "$NO_VOIP" python3 "$VERIF" enviar -p 5211 --tos 0x00 -n "$PRE_N" </dev/null >/dev/null || true   # BE -> EF
wait "$CAP_PID" || true
marca cap_premarcados udp/5212 AF41 $((PRE_N - 2))
verificar "udp/5212 enviado com ECN 2 chega com ECN 2 (ECN: ${M_ECN:-?})" bash -c "[[ '$M_ECN' =~ ^2:[0-9]+$ ]]"
marca cap_premarcados udp/5213 BE $((PRE_N - 2))
marca cap_premarcados udp/5211 EF $((PRE_N - 2))

secao "3) Classificador com o motor scapy"
if no "$NO_CLS" python3 -c 'import scapy.layers.inet' </dev/null >/dev/null 2>&1; then
  rc=0; cls ativar --motor scapy >"$T_DIR/ativar_scapy.txt" 2>&1 || rc=$?
  verificar "ativar --motor scapy com código 0 (foi $rc)" test "$rc" -eq 0
  carga scapy scapy
else
  aviso "Scapy não instalado na VM (sudo pip3 install scapy): cenário scapy não corrido"
fi

secao "4) Desativar: tudo volta ao inicial"
rc=0; cls desativar >"$T_DIR/desativar.txt" 2>&1 || rc=$?
verificar "desativar com código 0 (foi $rc)" test "$rc" -eq 0
verificar "tabela mangle do R2 igual à inicial" test "$MANGLE_ANTES" = "$(mangle)"
rc=0; cls estado >"$T_DIR/estado_inativa.txt" 2>&1 || rc=$?
verificar "estado com código 3 (inativa) (foi $rc)" test "$rc" -eq 3
captura cap_depois $((SONDA_T + 3))
sonda ef "$NO_VOIP" depois_ef || true
wait "$CAP_PID" || true
marca cap_depois udp/5211 BE 10

info "comparação (base dos gráficos): $T_DIR/comparacao.csv"
column -t -s, "$T_DIR/comparacao.csv" 2>/dev/null | sed 's/^/  /' || cat "$T_DIR/comparacao.csv"
terminar
