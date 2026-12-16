#!/usr/bin/env bash
# =============================================================================
# T15_monitor.sh — VNF Monitorização no R4-Monitor e cadeia completa (passos 14 e 15)
#
# O que testa (vnfs/monitor/monitor.sh e scripts/cadeia.sh, modo VM):
#   1) monitor ativar 2 vezes: código 0 nas duas, um só exporter (pgrep), um
#      só proxy na VM, a mesma tabela mangle do R4 (1 salto para QOS_MON e
#      N_REGRAS regras de contagem), `estado` com 0;
#   2) /metrics via vcmd no R4 (exporter.py obter): HELP e TYPE para todas as
#      métricas, nenhuma linha inválida, qos_exporter_up 1, as 3 fontes
#      lidas (/proc/net/dev, tc, iptables), contadores da eth1, do tbf e das
#      classes presentes;
#   3) caminho da VM (proxy em 127.0.0.1:PORTA_PROXY): as mesmas séries que
#      pelo vcmd, qos_exporter_up 1 e contadores que não descem;
#   4) cadeia completa R1 -> R2 -> R3 -> R4 (cadeia.sh ativar, `estado` com 0)
#      e `run.sh -t RUN_T --monitor`: contadores por classe na saída eth1 do
#      R4 coerentes com o tráfego gerado: AF41 ~ vídeo de 5 Mbit/s x RUN_T
#      (+-AF41_TOL), EF ~ VoIP 0,1 Mbit/s + sonda (EF_FATOR_MIN a
#      EF_FATOR_MAX x o esperado), BE >= BE_MIN_BYTES; bytes tx da eth1
#      (/proc/net/dev) iguais à soma das classes (+-ETH1_TOL); séries do
#      run.sh --monitor em run/monitor/debito.csv;
#   5) `monitor.sh recolher -t REC_T`: metricas.csv e debito.csv com linhas;
#   6) cadeia.sh desativar + monitor desativar outra vez: código 0, sem
#      exporter nem proxy, sem QOS_MON nem salto no R4, `estado` com 3,
#      /metrics sem resposta.
# No fim (trap), também em caso de erro ou Ctrl+C, desativa a cadeia e o monitor.
#
# Pré-condições: sessão CORE em Start (~40 s); NetfilterQueue na VM (o
#   classificador do R2 é ativado pela cadeia; sem ela: ERRO DE AMBIENTE);
#   porta PORTA_PROXY livre na VM.
# Duração: ~1,5 min.
# Como se executa (VM, fora dos nós):
#   sudo bash /home/core/qsi/testes/correr_todos.sh T15
#   sudo bash /home/core/qsi/testes/T15_monitor.sh
# Saída: experiments/testes/<data>/T15.txt e T15/ (/metrics antes/depois,
#   pelo vcmd e pelo proxy, mangle do R4, run/ com monitor/, recolha/).
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ------------------------- Critérios de aceitação ---------------------------
MON="$REPO_ROOT/vnfs/monitor/monitor.sh"
MON_PY="$REPO_ROOT/vnfs/monitor/exporter.py"
CADEIA="$REPO_ROOT/scripts/cadeia.sh"
PORTA_PROXY=9101                          # monitor.sh: PORTA_PROXY
N_REGRAS=6                                # 3 classes x (eth1, eth0)
PADRAO_EXP='monitor/[e]xporter\.py servir'
PADRAO_PROXY='monitor/[e]xporter\.py proxy'
RUN_T=20                                  # s de medição do run.sh (cenário 4)
# bytes IP esperados na saída eth1 durante o run (iperf3: K/M = 1000)
VIDEO_BPS=5000000; VIDEO_LEN=1200         # vídeo: 5 Mbit/s de dados UDP, 1200 B por datagrama
VOIP_BPS=100000;   VOIP_LEN=160           # VoIP: 0,1 Mbit/s, 160 B
SONDA_PPS=20;      SONDA_IP=92            # sonda: 20 pkt/s x (64 + 8 + 20) B
AF41_TOL=0.20                             # +-20 % sobre o esperado
EF_FATOR_MIN=0.7; EF_FATOR_MAX=1.5        # EF: VoIP + sonda (pacotes pequenos, mais variação)
BE_MIN_BYTES=1000000                      # bulk (~4 Mbit/s) + sonda BE: muito acima
ETH1_TOL=0.15                             # tx da eth1 vs soma das classes (Ethernet: +14 B/pacote)
DEB_MIN_LINHAS=10                         # linhas do debito.csv do run.sh --monitor
REC_T=5; REC_MIN_LINHAS=3                 # monitor.sh recolher
# ----------------------------------------------------------------------------

iniciar_teste T15 "VNF Monitorização no R4-Monitor e cadeia completa" \
  "$NO_SERVIDOR" "$NO_VOIP" "$NO_VIDEO" "$NO_BULK" "$NO_FW" "$NO_CLS" "$NO_POL" "$NO_GARGALO"
for f in "$MON" "$MON_PY" "$CADEIA"; do [ -f "$f" ] || erro_ambiente "não existe $f"; done
command -v pgrep >/dev/null 2>&1 || erro_ambiente "pgrep não encontrado na VM"
no "$NO_CLS" python3 -c 'import netfilterqueue' </dev/null >/dev/null 2>&1 || \
  erro_ambiente "falta a NetfilterQueue na VM, o classificador do R2 não arranca (ver README: sudo pip3 install NetfilterQueue)"

mon() { bash "$MON" "$@" --sessao "$SESS" </dev/null; }
cadeia() { bash "$CADEIA" "$@" --sessao "$SESS" </dev/null; }
n_proc() { pgrep -fc "$1" 2>/dev/null || true; }
mangle_r4() { no "$NO_GARGALO" iptables -w -t mangle -S </dev/null 2>&1 || true; }
via_vcmd() { no "$NO_GARGALO" python3 "$MON_PY" obter </dev/null >"$1" 2>/dev/null; }
via_proxy() { python3 "$MON_PY" obter --url "http://127.0.0.1:$PORTA_PROXY/metrics" </dev/null >"$1" 2>/dev/null; }
delta() { awk -v a="$1" -v b="$2" 'BEGIN { if (a == "" || b == "") print ""; else print b - a }'; }

ao_sair "bash '$MON' desativar --sessao '$SESS'"
ao_sair "bash '$CADEIA' desativar --sessao '$SESS'"
garantir_conectividade
garantir_tbf
garantir_servidor

secao "0) Estado inicial (sem monitor)"
mon desativar >"$T_DIR/desativar_inicial.txt" 2>&1 || erro_ambiente "monitor.sh desativar falhou no início (ver $T_DIR/desativar_inicial.txt)"
mangle_r4 >"$T_DIR/mangle_antes.txt"
info "$NO_GARGALO mangle: $(grep -c '^-A' "$T_DIR/mangle_antes.txt" || true) regra(s) antes de ativar"

secao "1) ativar 2 vezes (idempotente)"
rc=0; mon ativar >"$T_DIR/ativar1.txt" 2>&1 || rc=$?
sed 's/^/  /' "$T_DIR/ativar1.txt"
[ "$rc" -ne 2 ] || erro_ambiente "monitor.sh ativar com erro de ambiente (ver $T_DIR/ativar1.txt)"
verificar "1.º ativar com código 0 (foi $rc)" test "$rc" -eq 0
mangle_r4 >"$T_DIR/mangle1.txt"
rc=0; mon ativar >"$T_DIR/ativar2.txt" 2>&1 || rc=$?
verificar "2.º ativar com código 0 (foi $rc)" test "$rc" -eq 0
mangle_r4 >"$T_DIR/mangle2.txt"
verificar "mangle do R4 igual depois do 1.º e do 2.º ativar" cmp -s "$T_DIR/mangle1.txt" "$T_DIR/mangle2.txt"
verificar_num "saltos FORWARD -> QOS_MON" "$(grep -c -- '-j QOS_MON' "$T_DIR/mangle2.txt" || true)" entre 1 1
verificar_num "regras de contagem em QOS_MON" "$(grep -c '^-A QOS_MON ' "$T_DIR/mangle2.txt" || true)" entre "$N_REGRAS" "$N_REGRAS"
verificar_num "regras de contagem com alvo RETURN" "$(grep -c '^-A QOS_MON .* -j RETURN$' "$T_DIR/mangle2.txt" || true)" entre "$N_REGRAS" "$N_REGRAS"
verificar_num "processos do exporter (servir)" "$(n_proc "$PADRAO_EXP")" entre 1 1
verificar_num "processos do proxy na VM" "$(n_proc "$PADRAO_PROXY")" entre 1 1
rc=0; mon estado >"$T_DIR/estado_ativo.txt" 2>&1 || rc=$?
verificar "estado com código 0 (ativo) (foi $rc)" test "$rc" -eq 0

secao "2) /metrics via vcmd no $NO_GARGALO"
rc=0; via_vcmd "$T_DIR/metricas_vcmd.prom" || rc=$?
verificar "exporter.py obter no $NO_GARGALO com código 0 (foi $rc)" test "$rc" -eq 0
eval "$(metricas prom "$T_DIR/metricas_vcmd.prom" P_)"
verificar_num "qos_exporter_up" "$P_UP" entre 1 1
verificar_num "linhas # HELP" "$P_HELP" ">=" 15
verificar_num "linhas # TYPE" "$P_TYPE" ">=" 15
verificar_num "métricas sem # TYPE" "$P_SEM_TYPE" entre 0 0
verificar_num "linhas inválidas" "$P_INVALIDAS" entre 0 0
verificar_num "fontes lidas (proc_net_dev, tc, iptables)" "$P_FONTES_OK" entre 3 3
verificar_num "qos_class_rules" "$P_REGRAS" entre "$N_REGRAS" "$N_REGRAS"
verificar "qos_iface_bytes_total{iface=eth1,dir=tx} presente" test -n "$P_ETH1_TX_BYTES"
verificar "qos_tbf_sent_bytes_total{iface=eth1} presente (tbf do gargalo)" test -n "$P_TBF_BYTES"
verificar "qos_class_bytes_total{class=EF|AF41|BE,oif=eth1} presentes" test -n "$P_EF_BYTES" -a -n "$P_AF41_BYTES" -a -n "$P_BE_BYTES"
info "$(grep -c '^qos_' "$T_DIR/metricas_vcmd.prom" || true) amostras, $P_TYPE famílias"

secao "3) Caminho da VM: proxy em 127.0.0.1:$PORTA_PROXY"
rc=0; via_proxy "$T_DIR/metricas_proxy.prom" || rc=$?
verificar "GET http://127.0.0.1:$PORTA_PROXY/metrics com código 0 (foi $rc)" test "$rc" -eq 0
eval "$(metricas prom "$T_DIR/metricas_proxy.prom" X_)"
verificar_num "proxy: qos_exporter_up" "$X_UP" entre 1 1
metricas prom_series "$T_DIR/metricas_vcmd.prom" >"$T_DIR/series_vcmd.txt"
metricas prom_series "$T_DIR/metricas_proxy.prom" >"$T_DIR/series_proxy.txt"
verificar "proxy: as mesmas séries que pelo vcmd ($(wc -l <"$T_DIR/series_vcmd.txt"))" cmp -s "$T_DIR/series_vcmd.txt" "$T_DIR/series_proxy.txt"
verificar "proxy: tx da eth1 não desce (vcmd ${P_ETH1_TX_BYTES:-?}, proxy ${X_ETH1_TX_BYTES:-?})" \
  awk -v a="${P_ETH1_TX_BYTES:-x}" -v b="${X_ETH1_TX_BYTES:-y}" 'BEGIN { exit !(a ~ /^[0-9]+$/ && b ~ /^[0-9]+$/ && b + 0 >= a + 0) }'

secao "4) Cadeia completa R1 -> R2 -> R3 -> R4 e run.sh -t $RUN_T --monitor"
rc=0; cadeia ativar >"$T_DIR/cadeia_ativar.txt" 2>&1 || rc=$?
sed 's/^/  /' "$T_DIR/cadeia_ativar.txt"
[ "$rc" -eq 0 ] || erro_ambiente "cadeia.sh ativar falhou (código $rc; ver $T_DIR/cadeia_ativar.txt)"
rc=0; cadeia estado >"$T_DIR/cadeia_estado.txt" 2>&1 || rc=$?
sed -n '/== Resumo da cadeia/,$p' "$T_DIR/cadeia_estado.txt" | sed 's/^/  /'
verificar "cadeia.sh estado com código 0 (as 4 VNFs ativas) (foi $rc)" test "$rc" -eq 0
verificar_num "VNFs ativas no resumo da cadeia" "$(grep -cE '^ +(firewall|classificador|policer|monitor): ativa$' "$T_DIR/cadeia_estado.txt" || true)" entre 4 4
via_vcmd "$T_DIR/metricas_antes.prom" || true
rc=0
bash "$RUN" -t "$RUN_T" --monitor --etiqueta T15_cadeia --saida "$T_DIR/run" --sessao "$SESS" </dev/null >"$T_DIR/run.txt" 2>&1 || rc=$?
sed -n '/===== Resumo/,$p' "$T_DIR/run.txt" | sed 's/^/  /'
verificar "run.sh --monitor com código 0 (foi $rc)" test "$rc" -eq 0
via_vcmd "$T_DIR/metricas_depois.prom" || true
eval "$(metricas prom "$T_DIR/metricas_antes.prom" A_)"
eval "$(metricas prom "$T_DIR/metricas_depois.prom" Z_)"
D_EF="$(delta "$A_EF_BYTES" "$Z_EF_BYTES")"; D_AF="$(delta "$A_AF41_BYTES" "$Z_AF41_BYTES")"; D_BE="$(delta "$A_BE_BYTES" "$Z_BE_BYTES")"
P_SOMA="$(awk -v a="$(delta "$A_EF_PKT" "$Z_EF_PKT")" -v b="$(delta "$A_AF41_PKT" "$Z_AF41_PKT")" -v c="$(delta "$A_BE_PKT" "$Z_BE_PKT")" 'BEGIN { print a + b + c }')"
D_TX="$(delta "$A_ETH1_TX_BYTES" "$Z_ETH1_TX_BYTES")"
D_TBF="$(delta "$A_TBF_DROP" "$Z_TBF_DROP")"
ESP_AF="$(awk -v r="$VIDEO_BPS" -v l="$VIDEO_LEN" -v t="$RUN_T" -v p="$SONDA_PPS" -v s="$SONDA_IP" \
  'BEGIN { printf "%d", r / 8 * t * (l + 28) / l + p * s * t }')"
ESP_EF="$(awk -v r="$VOIP_BPS" -v l="$VOIP_LEN" -v t="$RUN_T" -v p="$SONDA_PPS" -v s="$SONDA_IP" \
  'BEGIN { printf "%d", r / 8 * t * (l + 28) / l + p * s * t }')"
verificar_num "AF41: bytes na eth1 do R4 durante o run (esperado ~$ESP_AF)" "$D_AF" entre \
  "$(awk -v e="$ESP_AF" -v f="$AF41_TOL" 'BEGIN { printf "%d", e * (1 - f) }')" "$(awk -v e="$ESP_AF" -v f="$AF41_TOL" 'BEGIN { printf "%d", e * (1 + f) }')"
verificar_num "EF: bytes na eth1 do R4 durante o run (esperado ~$ESP_EF)" "$D_EF" entre \
  "$(awk -v e="$ESP_EF" -v f="$EF_FATOR_MIN" 'BEGIN { printf "%d", e * f }')" "$(awk -v e="$ESP_EF" -v f="$EF_FATOR_MAX" 'BEGIN { printf "%d", e * f }')"
verificar_num "BE: bytes na eth1 do R4 durante o run" "$D_BE" ">=" "$BE_MIN_BYTES"
SOMA="$(awk -v a="$D_EF" -v b="$D_AF" -v c="$D_BE" 'BEGIN { if (a == "" || b == "" || c == "") print ""; else print a + b + c }')"
RAZ="$(awk -v t="$D_TX" -v s="$SOMA" 'BEGIN { if (t != "" && s > 0) printf "%.4f", t / s }')"
verificar_num "tx da eth1 (/proc/net/dev) / soma das classes ($D_TX / ${SOMA:-?} bytes)" "$RAZ" entre \
  "$(awk -v f="$ETH1_TOL" 'BEGIN { print 1 - f }')" "$(awk -v f="$ETH1_TOL" 'BEGIN { print 1 + f }')"
info "com o cabeçalho Ethernet (14 B x $P_SOMA pacotes) a soma das classes daria $(awk -v s="${SOMA:-0}" -v p="${P_SOMA:-0}" 'BEGIN { print s + 14 * p }') bytes; descartes no tbf: ${D_TBF:-?}"
info "débito médio por classe: EF $(awk -v b="$D_EF" -v t="$RUN_T" 'BEGIN { if (b != "") printf "%.3f", b * 8 / t / 1e6 }'), AF41 $(awk -v b="$D_AF" -v t="$RUN_T" 'BEGIN { if (b != "") printf "%.3f", b * 8 / t / 1e6 }') Mbit/s em $RUN_T s (BE inclui o bulk adiantado e a folga)"
verificar "run.sh --monitor gravou run/monitor/metricas.csv, debito.csv e resumo.txt" \
  test -s "$T_DIR/run/monitor/metricas.csv" -a -s "$T_DIR/run/monitor/debito.csv" -a -s "$T_DIR/run/monitor/resumo.txt"
eval "$(metricas linhas "$T_DIR/run/monitor/debito.csv" DB_)"
verificar_num "run/monitor/debito.csv: intervalos" "$DB_LINHAS" ">=" "$DEB_MIN_LINHAS"
[ -f "$T_DIR/run/monitor/resumo.txt" ] && sed 's/^/  /' "$T_DIR/run/monitor/resumo.txt"

secao "5) monitor.sh recolher -t $REC_T"
rc=0; mon recolher -t "$REC_T" -i 1 -o "$T_DIR/recolha" >"$T_DIR/recolher.txt" 2>&1 || rc=$?
verificar "recolher com código 0 (foi $rc)" test "$rc" -eq 0
eval "$(metricas linhas "$T_DIR/recolha/debito.csv" RD_)"
eval "$(metricas linhas "$T_DIR/recolha/metricas.csv" RM_)"
verificar_num "recolha/debito.csv: intervalos" "$RD_LINHAS" ">=" "$REC_MIN_LINHAS"
verificar_num "recolha/metricas.csv: linhas" "$RM_LINHAS" ">=" 50

secao "6) desativar (cadeia e monitor outra vez) e reposição"
rc=0; cadeia desativar >"$T_DIR/cadeia_desativar.txt" 2>&1 || rc=$?
sed 's/^/  /' "$T_DIR/cadeia_desativar.txt"
verificar "cadeia.sh desativar com código 0 (foi $rc)" test "$rc" -eq 0
rc=0; mon desativar >"$T_DIR/desativar2.txt" 2>&1 || rc=$?
verificar "2.º desativar do monitor com código 0 (foi $rc)" test "$rc" -eq 0
mangle_r4 >"$T_DIR/mangle_depois.txt"
verificar "sem cadeia QOS_MON nem salto na mangle do R4" bash -c "! grep -q 'QOS_MON' '$T_DIR/mangle_depois.txt'"
verificar_num "processos do exporter" "$(n_proc "$PADRAO_EXP")" entre 0 0
verificar_num "processos do proxy" "$(n_proc "$PADRAO_PROXY")" entre 0 0
rc=0; mon estado >"$T_DIR/estado_inativo.txt" 2>&1 || rc=$?
verificar "estado com código 3 (inativo) (foi $rc)" test "$rc" -eq 3
verificar "/metrics sem resposta via vcmd" bash -c "! vcmd -c '$SESS/$NO_GARGALO' -- python3 '$MON_PY' obter --timeout 2 >/dev/null 2>&1"
verificar "/metrics sem resposta no proxy" bash -c "! python3 '$MON_PY' obter --timeout 2 --url http://127.0.0.1:$PORTA_PROXY/metrics >/dev/null 2>&1"
rc=0; cadeia estado >"$T_DIR/cadeia_estado_final.txt" 2>&1 || rc=$?
verificar_num "VNFs ativas no fim" "$(grep -cE ': ativa$' "$T_DIR/cadeia_estado_final.txt" || true)" entre 0 0

terminar
