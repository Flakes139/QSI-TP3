#!/usr/bin/env bash
# =============================================================================
# T14_policer.sh — VNF Policiamento + Escalonamento no R3-Policer (passo 13)
#
# O que testa (vnfs/policer/policer.sh, modo VM):
#   1) ativar 2 vezes: código 0 nas duas, a mesma estrutura (classes, folhas e
#      filtros, sem os identificadores automáticos do u32/police), 4 classes
#      htb, 3 filtros u32 por dsfield, 1 police, folhas pfifo, `estado` com 0;
#   2) cadeia R1 firewall + R2 classificador + R3 policer, `run.sh -t RUN_T`
#      (bulk + VoIP + vídeo + 3 sondas): sonda EF com RTT p50 <= EF_P50_MAX e
#      p95 <= EF_P95_MAX; sonda BE com p50 >= BE_EF_RAZAO_MIN x o p50 da EF;
#      VoIP sem perda; vídeo ~5 Mbit/s com perda baixa; bulk ainda com débito;
#      contadores das classes EF, AF41 e BE a subir (prova de que o R2 marcou
#      e o R3 classificou só pelo DSCP); descartes do tbf do R4 (informativo:
#      a fila passa do R4 para o R3);
#   3) policer: vídeo a VIDEO_EXCESSO (acima do contrato), com os contadores
#      dropped/overlimits do police a subir e o débito recebido do vídeo em
#      ~5 Mbit/s (VIDEO_POL_MIN a VIDEO_POL_MAX);
#   4) desativar 2 vezes: código 0, eth1 do R3 volta a noqueue, `estado` com 3.
# No fim (trap), também em caso de erro ou Ctrl+C, desativa as VNFs que
# ativou: policer, classificador e firewall.
#
# Pré-condições: sessão CORE em Start (~40 s); NetfilterQueue instalada na VM
#   (o classificador do R2 precisa dela; sem ela: ERRO DE AMBIENTE).
# Duração: ~1,5 min.
# Como se executa (VM, fora dos nós):
#   sudo bash /home/core/qsi/testes/correr_todos.sh T14
#   sudo bash /home/core/qsi/testes/T14_policer.sh
# Saída: experiments/testes/<data>/T14.txt e T14/ (saídas das VNFs, tc -s
#   antes/depois, run/ do run.sh, JSON do vídeo em excesso, estado).
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ------------------------- Critérios de aceitação ---------------------------
POL="$REPO_ROOT/vnfs/policer/policer.sh"
FW="$REPO_ROOT/vnfs/firewall/firewall.sh"
CLS="$REPO_ROOT/vnfs/classifier/classifier.sh"
IF_POL="eth1"
C_EF="1:10"; C_AF41="1:20"; C_BE="1:30"   # classes do policer.sh
N_CLASSES=4; N_FILTROS=3
RUN_T=30                                  # s de medição do run.sh (cenário 2)
EF_P50_MAX=5                              # ms (sem QoS: ~99 ms)
EF_P95_MAX=20                             # ms (sem QoS: ~110 ms)
BE_EF_RAZAO_MIN=5                         # p50 BE / p50 EF
VOIP_PERDA_MAX=1.0                        # %
VIDEO_MIN=4.6; VIDEO_MAX=5.2              # Mbit/s recebidos (5 Mbit/s nominais)
VIDEO_PERDA_MAX=1.0                       # % (dentro do contrato o police não descarta)
BULK_MIN=2                                # Mbit/s (sobra ~4 Mbit/s para o BE)
SONDA_PERDA_MAX=1.0                       # % na sonda EF
EF_PKT_MIN=1000                           # pacotes na classe EF durante o run (VoIP ~2300 + sonda 600)
AF41_PKT_MIN=5000                         # pacotes na classe AF41 (vídeo ~15600 + sonda 600)
BE_PKT_MIN=1000                           # pacotes na classe BE (bulk, sonda BE)
VIDEO_EXCESSO="7M"; VIDEO_EXCESSO_T=10    # vídeo acima do contrato (cenário 3)
VIDEO_POL_MIN=4.5; VIDEO_POL_MAX=5.5      # Mbit/s recebidos com o police (5 Mbit/s +-10 %)
POLICE_DROP_MIN=100                       # pacotes descartados pelo police no cenário 3
# ----------------------------------------------------------------------------

iniciar_teste T14 "VNF Policiamento + Escalonamento no R3-Policer" \
  "$NO_SERVIDOR" "$NO_VOIP" "$NO_VIDEO" "$NO_BULK" "$NO_FW" "$NO_CLS" "$NO_POL" "$NO_GARGALO"
for f in "$POL" "$FW" "$CLS"; do [ -f "$f" ] || erro_ambiente "não existe $f"; done
no "$NO_CLS" python3 -c 'import netfilterqueue' </dev/null >/dev/null 2>&1 || \
  erro_ambiente "falta a NetfilterQueue na VM, o classificador do R2 não arranca (ver README: sudo pip3 install NetfilterQueue)"

pol() { bash "$POL" "$@" --sessao "$SESS" </dev/null; }
fw()  { bash "$FW" "$@" --sessao "$SESS" </dev/null; }
cls() { bash "$CLS" "$@" --sessao "$SESS" </dev/null; }
tcs() { no "$NO_POL" tc "$@" dev "$IF_POL" </dev/null 2>&1 || true; }
# estrutura sem os identificadores automáticos (fh/ht do u32, índice do police)
assinatura() {
  { tcs qdisc show; tcs class show; tcs filter show; } |
    sed -E 's/fh [0-9a-f:]+//; s/key ht [0-9a-f]+ bkt [0-9a-f]+//; s/police 0x[0-9a-f]+/police/; s/ +$//'
}
delta() { awk -v a="$1" -v b="$2" 'BEGIN { if (a == "" || b == "") print ""; else print b - a }'; }
tbf_drop() { bash "$BOTTLENECK" --sessao "$SESS" --show </dev/null >"$1" 2>&1 || true; eval "$(metricas tbf "$1" X_)"; echo "${X_TBF_DROP:-}"; }

ao_sair "bash '$POL' desativar --sessao '$SESS'"
garantir_conectividade
garantir_tbf
garantir_servidor

secao "0) Estado inicial (sem policer)"
pol desativar >"$T_DIR/desativar_inicial.txt" 2>&1 || erro_ambiente "policer.sh desativar falhou no início (ver $T_DIR/desativar_inicial.txt)"
tcs qdisc show >"$T_DIR/qdisc_antes.txt"
info "$NO_POL $IF_POL sem policer: $(head -1 "$T_DIR/qdisc_antes.txt")"

secao "1) ativar 2 vezes (idempotente)"
rc=0; pol ativar >"$T_DIR/ativar1.txt" 2>&1 || rc=$?
sed 's/^/  /' "$T_DIR/ativar1.txt"
verificar "1.º ativar com código 0 (foi $rc)" test "$rc" -eq 0
S1="$(assinatura)"; echo "$S1" >"$T_DIR/estrutura1.txt"
rc=0; pol ativar >"$T_DIR/ativar2.txt" 2>&1 || rc=$?
verificar "2.º ativar com código 0 (foi $rc)" test "$rc" -eq 0
S2="$(assinatura)"; echo "$S2" >"$T_DIR/estrutura2.txt"
verificar "estrutura (qdiscs, classes, filtros) igual depois do 1.º e do 2.º ativar" test "$S1" = "$S2"
verificar "htb 1: na raiz da $IF_POL" contem '^qdisc htb 1: root' "$T_DIR/estrutura2.txt"
verificar_num "classes htb" "$(grep -c '^class htb' <<<"$S2" || true)" entre "$N_CLASSES" "$N_CLASSES"
verificar_num "filtros u32 com flowid" "$(grep -c 'flowid' <<<"$S2" || true)" entre "$N_FILTROS" "$N_FILTROS"
verificar_num "filtros dsfield EF (0xb8/0xfc), AF41 (0x88/0xfc) e CS6 (0xc0/0xc0)" \
  "$(grep -Ec 'match 00(b8|88)0000/00fc0000 at 0|match 00c00000/00c00000 at 0' <<<"$S2" || true)" entre 3 3
verificar_num "ações police" "$(grep -c 'police' <<<"$S2" || true)" entre 1 1
verificar_num "folhas pfifo (EF, AF41, BE)" "$(grep -Ec '^qdisc pfifo (10|20|30): parent 1:(10|20|30)' <<<"$S2" || true)" entre 3 3
rc=0; pol estado >"$T_DIR/estado_ativo.txt" 2>&1 || rc=$?
verificar "estado com código 0 (ativo) (foi $rc)" test "$rc" -eq 0

secao "2) Cadeia R1 + R2 + R3 com as 3 classes (run.sh -t $RUN_T)"
ao_sair "bash '$FW' desativar --sessao '$SESS'"
rc=0; fw ativar >"$T_DIR/fw_ativar.txt" 2>&1 || rc=$?
[ "$rc" -eq 0 ] || { sed 's/^/  /' "$T_DIR/fw_ativar.txt"; erro_ambiente "firewall.sh ativar falhou (código $rc; ver $T_DIR/fw_ativar.txt)"; }
info "firewall do R1 ativa"
ao_sair "bash '$CLS' desativar --sessao '$SESS'"
rc=0; cls ativar >"$T_DIR/cls_ativar.txt" 2>&1 || rc=$?
[ "$rc" -eq 0 ] || { sed 's/^/  /' "$T_DIR/cls_ativar.txt"; erro_ambiente "classifier.sh ativar falhou (código $rc; ver $T_DIR/cls_ativar.txt; NetfilterQueue instalada? sudo bash $CLS ativar)"; }
info "classificador do R2 ativo"
pol ativar >/dev/null 2>&1 || true       # contadores a zero antes da medição
tcs -s class show >"$T_DIR/classes_antes.txt"
tcs -s filter show >"$T_DIR/filtros_antes.txt"
TBF0="$(tbf_drop "$T_DIR/tbf_antes.txt")"
rc=0
bash "$RUN" -t "$RUN_T" --etiqueta T14_cadeia --saida "$T_DIR/run" --sessao "$SESS" </dev/null >"$T_DIR/run.txt" 2>&1 || rc=$?
sed -n '/===== Resumo/,$p' "$T_DIR/run.txt" | sed 's/^/  /'
verificar "run.sh com código 0 (foi $rc)" test "$rc" -eq 0
tcs -s class show >"$T_DIR/classes_depois.txt"
tcs -s filter show >"$T_DIR/filtros_depois.txt"
TBF1="$(tbf_drop "$T_DIR/tbf_depois.txt")"

eval "$(metricas iperf "$T_DIR/run/voip.json" V_)"
eval "$(metricas iperf "$T_DIR/run/video.json" D_)"
eval "$(metricas iperf "$T_DIR/run/bulk.json" B_)"
eval "$(metricas sonda "$T_DIR/run/rtt_ef.json" EF_)"
eval "$(metricas sonda "$T_DIR/run/rtt_af41.json" AF_)"
eval "$(metricas sonda "$T_DIR/run/rtt_be.json" BE_)"
verificar_num "sonda EF: RTT p50 (ms)" "$EF_P50" "<=" "$EF_P50_MAX"
verificar_num "sonda EF: RTT p95 (ms)" "$EF_P95" "<=" "$EF_P95_MAX"
verificar_num "sonda EF: perda (%)" "$EF_PERDA" "<=" "$SONDA_PERDA_MAX"
RAZAO="$(awk -v a="${BE_P50:-}" -v b="${EF_P50:-}" 'BEGIN { if (a != "" && b > 0) printf "%.1f", a / b }')"
verificar_num "sonda BE p50 / sonda EF p50 (BE ${BE_P50:-?} ms, EF ${EF_P50:-?} ms)" "$RAZAO" ">=" "$BE_EF_RAZAO_MIN"
info "sonda AF41: RTT p50 ${AF_P50:-?} ms, p95 ${AF_P95:-?} ms, perda ${AF_PERDA:-?} %"
verificar_num "VoIP: perda (%)" "$V_PERDA" "<=" "$VOIP_PERDA_MAX"
verificar_num "vídeo: débito recebido (Mbit/s)" "$D_RECEBIDO" entre "$VIDEO_MIN" "$VIDEO_MAX"
verificar_num "vídeo: perda (%)" "$D_PERDA" "<=" "$VIDEO_PERDA_MAX"
verificar_num "bulk: débito recebido (Mbit/s)" "$B_DEBITO" ">=" "$BULK_MIN"
for par in "EF:$C_EF:$EF_PKT_MIN" "AF41:$C_AF41:$AF41_PKT_MIN" "BE:$C_BE:$BE_PKT_MIN"; do
  IFS=: read -r nome c1 c2 minimo <<<"$par"
  eval "$(metricas tc_classe "$T_DIR/classes_antes.txt" "$c1:$c2" A_)"
  eval "$(metricas tc_classe "$T_DIR/classes_depois.txt" "$c1:$c2" Z_)"
  verificar_num "classe $nome ($c1:$c2): pacotes durante o run" "$(delta "$A_PACOTES" "$Z_PACOTES")" ">=" "$minimo"
  info "classe $nome ($c1:$c2): descartes na fila durante o run: $(delta "$A_DESCARTES" "$Z_DESCARTES")"
done
eval "$(metricas tc_police "$T_DIR/filtros_antes.txt" PA_)"
eval "$(metricas tc_police "$T_DIR/filtros_depois.txt" PZ_)"
info "police AF41 dentro do contrato: $(delta "$PA_DESCARTES" "$PZ_DESCARTES") descartado(s) de $(delta "$PA_PACOTES" "$PZ_PACOTES") pacote(s)"
info "tbf do R4: $(delta "$TBF0" "$TBF1") descarte(s) durante o run (baseline: ~188 por repetição de 60 s; com o R3 a 9,5 Mbit/s espera-se ~0)"
rc=0; pol estado >"$T_DIR/estado_cadeia.txt" 2>&1 || rc=$?
sed -n '/== Resumo por classe/,$p' "$T_DIR/estado_cadeia.txt" | sed 's/^/  /'

secao "3) Policer: vídeo a $VIDEO_EXCESSO (acima do contrato de 5 Mbit/s)"
tcs -s filter show >"$T_DIR/filtros_pol_antes.txt"
rc=0
no "$NO_VIDEO" bash "$REPO_ROOT/traffic/video.sh" -t "$VIDEO_EXCESSO_T" -b "$VIDEO_EXCESSO" -s "$SERVER_IP" \
   -o "$T_DIR/video_excesso.json" </dev/null >"$T_DIR/video_excesso.log" 2>&1 || rc=$?
verificar "video.sh -b $VIDEO_EXCESSO com código 0 (foi $rc)" test "$rc" -eq 0
tcs -s filter show >"$T_DIR/filtros_pol_depois.txt"
eval "$(metricas iperf "$T_DIR/video_excesso.json" X_)"
eval "$(metricas tc_police "$T_DIR/filtros_pol_antes.txt" PA_)"
eval "$(metricas tc_police "$T_DIR/filtros_pol_depois.txt" PZ_)"
info "vídeo enviado ${X_ENVIADO:-?} Mbit/s, perda ${X_PERDA:-?} %, police ${PZ_TAXA:-?}"
verificar_num "police: pacotes descartados (dropped)" "$(delta "$PA_DESCARTES" "$PZ_DESCARTES")" ">=" "$POLICE_DROP_MIN"
verificar_num "police: overlimits" "$(delta "$PA_OVERLIMITS" "$PZ_OVERLIMITS")" ">=" 1
verificar_num "vídeo: débito recebido com o police (Mbit/s)" "$X_RECEBIDO" entre "$VIDEO_POL_MIN" "$VIDEO_POL_MAX"

secao "4) desativar (2 vezes) e reposição"
rc=0; pol desativar >"$T_DIR/desativar1.txt" 2>&1 || rc=$?
sed 's/^/  /' "$T_DIR/desativar1.txt"
verificar "1.º desativar com código 0 (foi $rc)" test "$rc" -eq 0
rc=0; pol desativar >"$T_DIR/desativar2.txt" 2>&1 || rc=$?
verificar "2.º desativar com código 0 (foi $rc)" test "$rc" -eq 0
tcs qdisc show >"$T_DIR/qdisc_depois.txt"
verificar "$NO_POL $IF_POL volta a noqueue ($(head -1 "$T_DIR/qdisc_depois.txt"))" contem '^qdisc noqueue' "$T_DIR/qdisc_depois.txt"
verificar "sem htb na $IF_POL" bash -c "! grep -q '^qdisc htb' '$T_DIR/qdisc_depois.txt'"
rc=0; pol estado >"$T_DIR/estado_inativo.txt" 2>&1 || rc=$?
verificar "estado com código 3 (inativo) (foi $rc)" test "$rc" -eq 3

terminar
