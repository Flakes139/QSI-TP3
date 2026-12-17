#!/usr/bin/env bash
# =============================================================================
# run.sh — Lançador do tráfego das 3 classes, das sondas de RTT e do intruso, passos 5 e 5a
#
# Corre num terminal normal da VM, FORA dos nós, com a sessão do CORE em Start
# (e depois de `scripts/bottleneck.sh`). Usa `vcmd` para correr cada script de
# `traffic/` no seu nó:
#   1) Servidor    servidor.sh   (iperf3 -s em 5201, 5202, 5203 e eco UDP das sondas
#                                em 5211, 5212, 5213; espera que fiquem à escuta)
#   2) PC-Bulk     bulk.sh       (TCP sem limite) — começa BULK_AVANCO s antes,
#                                para a fila do gargalo já estar cheia quando as
#                                outras classes arrancam, e acaba BULK_FOLGA s depois
#   3) em simultâneo, durante DURACAO s:
#      PC-VoIP     voip.sh       (UDP 100 kbit/s, payload 160 B, 5201)
#      PC-Video    video.sh      (UDP 5 Mbit/s, 5202)
#      sondas de RTT (rtt_probe.py, 20 pacotes/s de 64 B), sempre as 3, mesmo com --so:
#        PC-VoIP  -> 5211/udp (EF)   PC-Video -> 5212/udp (AF41)   PC-Bulk -> 5213/udp (BE)
#      PC-VoIP     ping          (só com --ping; diagnóstico: o ICMP é BE no R2)
#   4) opcional (--intruso): PC-Intruso intruso.sh, INTRUSO_ATRASO s depois do passo 3
#   opcional (--monitor): grava as métricas do exporter do R4 (passo 14) em
#      CSV durante toda a experiência (vnfs/monitor/coletor.py, via vcmd), em
#      monitor/ (metricas.csv, debito.csv, resumo.txt); precisa do monitor
#      ativo (vnfs/monitor/ativar.sh ou scripts/cadeia.sh ativar), senão só avisa
#   5) resumo por classe (débito, jitter, perda, retransmissões) e por sonda
#      (RTT p50/p95, jitter, perda)
#
# Resultados em experiments/traffic/<AAAAMMDD_HHMMSS>[_ETIQUETA]/ (pasta
# resolvida a partir da localização deste script, seja qual for o diretório
# atual): voip.json, video.json, bulk.json (saída -J do iperf3, para o
# script de análise do passo 8), rtt_ef.csv/.json, rtt_af41.csv/.json,
# rtt_be.csv/.json (sondas: RTT por pacote e resumo), ping.txt, intruso.txt,
# *.log (stderr de cada nó), meta.txt (parâmetros, sessão, qdisc do gargalo)
# e resumo.txt.
# Os ficheiros passam a pertencer a $SUDO_USER.
#
# Como se executa (o repositório na VM está em /home/core/qsi e também na
# pasta partilhada /media/sf_QSI-TP3; qualquer dos dois caminhos serve):
#   sudo bash /home/core/qsi/traffic/run.sh                     # 3 classes + 3 sondas, 30 s
#   sudo bash /home/core/qsi/traffic/run.sh -t 60               # 60 s
#   sudo bash /home/core/qsi/traffic/run.sh --so voip,bulk      # só algumas classes
#   sudo bash /home/core/qsi/traffic/run.sh --intruso           # mais as tentativas do intruso
#   sudo bash /home/core/qsi/traffic/run.sh --monitor           # mais as séries do R4 em CSV (passo 14)
#   sudo bash /home/core/qsi/traffic/run.sh --sem-sondas --ping # ping em vez das sondas
#   sudo bash /home/core/qsi/traffic/run.sh --etiqueta baseline # sufixo na pasta de resultados
#   sudo bash /home/core/qsi/traffic/run.sh --sessao /tmp/pycore.1
#   sudo bash /home/core/qsi/traffic/run.sh --saida /home/core/qsi/experiments/baseline/X/r1
#
# Opções:
#   -t | --duracao SEG   duração da medição (VoIP, vídeo, sondas, ping)
#   --so LISTA           classes de tráfego a lançar, separadas por vírgulas, de:
#                        voip,video,bulk (por omissão todas; 'ping' na lista = --ping).
#                        Não afeta as sondas: correm sempre as 3, porque são leves
#                        e dão a comparação entre classes
#   --sem-sondas         não lança as sondas de RTT (nem o eco no Servidor)
#   --ping               lança também o ping do PC-VoIP (diagnóstico, BE)
#   --intruso            corre também traffic/intruso.sh no PC-Intruso
#   --monitor            grava as métricas do R4 em monitor/ (débito por classe DSCP,
#                        tx da eth1, descartes e fila do tbf), de MONITOR_INTERVALO em
#                        MONITOR_INTERVALO s; sem o monitor ativo, só avisa
#   --video-taxa TAXA    taxa do vídeo no iperf3 -b (omissão: VIDEO_RATE; ex.: 7M no
#                        cenário agressivo do passo 17/18, acima do contrato de 5 Mbit/s)
#   --bulk-fluxos N      fluxos TCP em paralelo no bulk (iperf3 -P; omissão: BULK_FLUXOS)
#   --etiqueta NOME      acrescenta _NOME ao nome da pasta de resultados
#   --saida DIR          grava os resultados em DIR (criada se não existir) em vez de
#                        experiments/traffic/<AAAAMMDD_HHMMSS>[_ETIQUETA]/; a etiqueta
#                        fica só no meta.txt e no resumo (usado por scripts/baseline.sh)
#   --sessao DIR         diretório da sessão CORE (por omissão: o /tmp/pycore.* mais recente)
#   -h | --help          esta ajuda
#
# Código de saída: 0 se todos os clientes terminarem sem erro, 1 se algum
# falhar, 2 em erro de utilização ou de ambiente.
# =============================================================================
set -euo pipefail

# ------------------------------- Parâmetros ---------------------------------
DURACAO=30                        # s de medição (VoIP, vídeo, sondas, ping)
BULK_AVANCO=5                     # s que o bulk começa antes das outras classes
BULK_FOLGA=2                      # s que o bulk continua depois das outras classes
INTRUSO_ATRASO=3                  # s depois do arranque do VoIP/vídeo
SERVER_IP="10.0.2.10"
VOIP_PORT=5201;  VOIP_RATE="100K"; VOIP_LEN=160      # UDP -> EF no R2
VIDEO_PORT=5202; VIDEO_RATE="5M";  VIDEO_LEN=1200    # UDP -> AF41 no R2
BULK_PORT=5203;  BULK_RATE=0                         # TCP -> BE no R2 (0 = sem limite)
BULK_FLUXOS=1                     # fluxos TCP em paralelo no bulk (iperf3 -P)
PING_INTERVALO=0.2                # s entre pings (o R1 aceita até 10/s, passo 11)
MONITOR_INTERVALO=1               # s entre amostras do monitor do R4 (--monitor, passo 14)
# Sondas de RTT (passo 5a): classe -> porta UDP do eco no Servidor e nó de origem
SONDAS=(ef af41 be)
declare -A SONDA_PORTA=([ef]=5211 [af41]=5212 [be]=5213)
declare -A SONDA_NO=([ef]="PC-VoIP" [af41]="PC-Video" [be]="PC-Bulk")
SONDA_TAXA=20                     # pacotes/s
SONDA_TAMANHO=64                  # bytes de payload UDP
SONDA_TIMEOUT=1                   # s sem resposta -> perdido
# Nós do CORE (hostnames da topologia)
NO_SERVIDOR="Servidor"; NO_VOIP="PC-VoIP"; NO_VIDEO="PC-Video"
NO_BULK="PC-Bulk"; NO_INTRUSO="PC-Intruso"; NO_GARGALO="R4-Monitor"; IF_GARGALO="eth1"
CLASSES_VALIDAS=(voip video bulk ping)   # 'ping' aceite por compatibilidade (= --ping)
# ----------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_BASE="$REPO_ROOT/experiments/traffic"
MON_EXPORTER="$REPO_ROOT/vnfs/monitor/exporter.py"
MON_COLETOR="$REPO_ROOT/vnfs/monitor/coletor.py"

SEL_TXT="voip,video,bulk"
INTRUSO=0
COM_SONDAS=1
PING=0
ETIQUETA=""
SESS=""
SAIDA=""
MONITOR=0
MON_PID=""
MON_ESTADO="não (usar --monitor)"

usage() { awk 'NR>2 && /^# =+$/ {exit} NR>2 {sub(/^# ?/, ""); print}' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    -t|--duracao) DURACAO="${2:?falta a duração}"; shift 2 ;;
    --so)         SEL_TXT="${2:?falta a lista de classes}"; shift 2 ;;
    --intruso)    INTRUSO=1; shift ;;
    --monitor)    MONITOR=1; shift ;;
    --sem-sondas) COM_SONDAS=0; shift ;;
    --ping)       PING=1; shift ;;
    --video-taxa) VIDEO_RATE="${2:?falta a taxa do vídeo}"; shift 2 ;;
    --bulk-fluxos) BULK_FLUXOS="${2:?falta o número de fluxos}"; shift 2 ;;
    --etiqueta)   ETIQUETA="${2:?falta a etiqueta}"; shift 2 ;;
    --sessao)     SESS="${2:?falta o diretório da sessão}"; shift 2 ;;
    --saida)      SAIDA="${2:?falta o diretório de saída}"; shift 2 ;;
    -h|--help)    usage; exit 0 ;;
    *) echo "Opção desconhecida: $1" >&2; usage >&2; exit 2 ;;
  esac
done

in_list() { local x="$1"; shift; local e; for e in "$@"; do [ "$e" = "$x" ] && return 0; done; return 1; }

IFS=',' read -r -a SEL <<<"$SEL_TXT"
for c in "${SEL[@]}"; do
  in_list "$c" "${CLASSES_VALIDAS[@]}" || { echo "Classe desconhecida em --so: '$c' (válidas: ${CLASSES_VALIDAS[*]})" >&2; exit 2; }
done
# o ping deixa de ser uma classe de tráfego: só é lançado com --ping
SEL_CLS=()
for c in "${SEL[@]}"; do
  if [ "$c" = ping ]; then PING=1; else SEL_CLS+=("$c"); fi
done
SEL=("${SEL_CLS[@]+"${SEL_CLS[@]}"}")
sel() { [ "${#SEL[@]}" -gt 0 ] && in_list "$1" "${SEL[@]}"; }
[ "${#SEL[@]}" -gt 0 ] || [ "$COM_SONDAS" -eq 1 ] || [ "$PING" -eq 1 ] || { echo "Nada para lançar." >&2; exit 2; }
[[ "$DURACAO" =~ ^[0-9]+$ ]] && [ "$DURACAO" -gt 0 ] || { echo "Duração inválida: $DURACAO" >&2; exit 2; }
[[ "$BULK_FLUXOS" =~ ^[0-9]+$ ]] && [ "$BULK_FLUXOS" -ge 1 ] || { echo "Número de fluxos do bulk inválido: $BULK_FLUXOS" >&2; exit 2; }
[[ "$VIDEO_RATE" =~ ^[0-9.]+[KMG]?$ ]] || { echo "Taxa do vídeo inválida: $VIDEO_RATE (ex.: 5M, 7M, 6500K)" >&2; exit 2; }

# ------------------------------ Preparação ----------------------------------
if [ "$EUID" -ne 0 ]; then
  echo "É preciso root para usar o vcmd: sudo bash $0" >&2; exit 2
fi
command -v vcmd >/dev/null 2>&1 || { echo "vcmd não encontrado (correr na VM do CORE, fora dos nós)." >&2; exit 2; }
if [ -z "$SESS" ]; then
  SESS=$(ls -d /tmp/pycore.* 2>/dev/null | sort -t. -k2 -n | tail -1 || true)
fi
if [ -z "$SESS" ] || [ ! -d "$SESS" ]; then
  echo "Nenhuma sessão CORE ativa encontrada (carregue em Start ou use --sessao)." >&2; exit 2
fi
NEEDED=("$NO_SERVIDOR")
sel voip  && NEEDED+=("$NO_VOIP")
[ "$PING" -eq 1 ] && NEEDED+=("$NO_VOIP")
if [ "$COM_SONDAS" -eq 1 ]; then
  for s in "${SONDAS[@]}"; do NEEDED+=("${SONDA_NO[$s]}"); done
fi
sel video && NEEDED+=("$NO_VIDEO")
sel bulk  && NEEDED+=("$NO_BULK")
[ "$INTRUSO" -eq 1 ] && NEEDED+=("$NO_INTRUSO")
[ "$MONITOR" -eq 1 ] && NEEDED+=("$NO_GARGALO")
for n in "${NEEDED[@]}"; do
  [ -S "$SESS/$n" ] || { echo "Nó $n não encontrado na sessão ($SESS/$n)." >&2; exit 2; }
done

# Executa um comando num nó do CORE
# LC_ALL=C: no locale pt_PT o ping rejeita "-i 0.2" (espera vírgula) e traduz o output
no() { local n="$1"; shift; vcmd -c "$SESS/$n" -- env LC_ALL=C "$@"; }

STAMP="$(date +%Y%m%d_%H%M%S)"
if [ -n "$SAIDA" ]; then
  mkdir -p "$SAIDA"
  OUT="$(cd "$SAIDA" && pwd)"
  OUT_BASE="$(dirname "$OUT")"
else
  OUT="$OUT_BASE/$STAMP${ETIQUETA:+_$ETIQUETA}"
  mkdir -p "$OUT"
fi

fix_owner() {
  if [ -n "${SUDO_USER:-}" ]; then
    local grp; grp="$(id -gn "$SUDO_USER" 2>/dev/null || echo "$SUDO_USER")"
    # numa pasta partilhada do VirtualBox (vboxsf) o chown não tem efeito: ignorar erros
    chown -R "$SUDO_USER:$grp" "$OUT" 2>/dev/null || true
    chown "$SUDO_USER:$grp" "$OUT_BASE" "$REPO_ROOT/experiments" 2>/dev/null || true
  fi
}

declare -A PIDS=()
cleanup() {
  local p n
  echo; echo "Interrompido: a parar os clientes..." >&2
  for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null || true; done
  [ -n "$MON_PID" ] && kill -TERM "$MON_PID" 2>/dev/null || true
  for n in "$NO_VOIP" "$NO_VIDEO" "$NO_BULK" "$NO_INTRUSO"; do
    [ -S "$SESS/$n" ] && no "$n" pkill -f "iperf3 -c" 2>/dev/null || true
    [ -S "$SESS/$n" ] && no "$n" pkill -f "rtt_probe\.py cliente" 2>/dev/null || true
  done
  [ -S "$SESS/$NO_VOIP" ] && no "$NO_VOIP" pkill -x ping 2>/dev/null || true
  fix_owner
  exit 130
}
trap cleanup INT TERM

# Gargalo: avisar se o tbf do passo 4a não estiver aplicado
QDISC="$(no "$NO_GARGALO" tc qdisc show dev "$IF_GARGALO" 2>/dev/null || true)"
if grep -Eq '^qdisc tbf [0-9a-f]*: root' <<<"$QDISC"; then
  TBF_ESTADO="OK"
else
  TBF_ESTADO="AUSENTE"
  echo "[AVISO] sem tbf na $IF_GARGALO do $NO_GARGALO: o sentido clientes -> Servidor não tem gargalo." >&2
  echo "        Aplicar antes: sudo bash $REPO_ROOT/scripts/bottleneck.sh" >&2
fi

BULK_T=$((BULK_AVANCO + DURACAO + BULK_FOLGA))

# Monitor do R4 (--monitor): o exporter tem de responder
if [ "$MONITOR" -eq 1 ]; then
  MON_TXT="$(no "$NO_GARGALO" python3 "$MON_EXPORTER" obter </dev/null 2>/dev/null || true)"
  if grep -q '^qos_exporter_up 1' <<<"$MON_TXT"; then
    MON_ESTADO="sim (exporter do $NO_GARGALO, amostras de $MONITOR_INTERVALO s em monitor/)"
  else
    MON_ESTADO="pedido, mas o exporter do $NO_GARGALO não responde (sem séries)"
    MONITOR=0
    echo "[AVISO] --monitor: o exporter do $NO_GARGALO não responde; ativar antes: sudo bash $REPO_ROOT/vnfs/monitor/ativar.sh" >&2
  fi
fi
PING_N=$(awk -v d="$DURACAO" -v i="$PING_INTERVALO" 'BEGIN{printf "%d", int(d/i + 0.5)}')

{
  echo "Data:           $(date '+%Y-%m-%d %H:%M:%S')"
  echo "Sessão:         $SESS"
  echo "Repositório:    $REPO_ROOT"
  echo "Commit:         $(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo '?')"
  echo "Etiqueta:       ${ETIQUETA:-(nenhuma)}"
  echo "Classes:        ${SEL[*]:-(nenhuma)}$([ "$INTRUSO" -eq 1 ] && echo ' + intruso')"
  echo "Duração:        $DURACAO s (bulk: $BULK_T s, começa $BULK_AVANCO s antes)"
  echo "VoIP:           $SERVER_IP:$VOIP_PORT/udp $VOIP_RATE, payload $VOIP_LEN B"
  echo "Vídeo:          $SERVER_IP:$VIDEO_PORT/udp $VIDEO_RATE, payload $VIDEO_LEN B"
  echo "Bulk:           $SERVER_IP:$BULK_PORT/tcp, taxa $BULK_RATE (0 = sem limite), $BULK_FLUXOS fluxo(s)"
  if [ "$COM_SONDAS" -eq 1 ]; then
    for s in "${SONDAS[@]}"; do
      echo "Sonda $(printf '%-10s' "$s")${SONDA_NO[$s]} -> $SERVER_IP:${SONDA_PORTA[$s]}/udp, $SONDA_TAXA pkt/s, $SONDA_TAMANHO B, timeout $SONDA_TIMEOUT s"
    done
  else
    echo "Sondas:         desligadas (--sem-sondas)"
  fi
  if [ "$PING" -eq 1 ]; then
    echo "Ping:           $PING_N pings, intervalo $PING_INTERVALO s"
  else
    echo "Ping:           não (usar --ping)"
  fi
  echo "tbf gargalo:    $TBF_ESTADO"
  echo "Monitor R4:     $MON_ESTADO"
  echo "tc qdisc show dev $IF_GARGALO ($NO_GARGALO):"
  sed 's/^/  /' <<<"${QDISC:-(vazio)}"
} > "$OUT/meta.txt"

echo "Sessão: $SESS"
echo "Resultados: $OUT"

# ------------------------------ Execução ------------------------------------
SRV_ARGS=()
if [ "$COM_SONDAS" -eq 1 ]; then
  echo "1) Servidor: iperf3 à escuta em $VOIP_PORT, $VIDEO_PORT, $BULK_PORT e eco das sondas em ${SONDA_PORTA[ef]}, ${SONDA_PORTA[af41]}, ${SONDA_PORTA[be]}/udp..."
else
  echo "1) Servidor: iperf3 à escuta em $VOIP_PORT, $VIDEO_PORT, $BULK_PORT (sem sondas)..."
  SRV_ARGS+=(--sem-eco)
fi
if ! no "$NO_SERVIDOR" bash "$SCRIPT_DIR/servidor.sh" "${SRV_ARGS[@]+"${SRV_ARGS[@]}"}" </dev/null | tee "$OUT/servidor.txt" | sed 's/^/   /'; then
  echo "[FALHA] os servidores (iperf3 ou eco das sondas) não ficaram à escuta (ver $OUT/servidor.txt)." >&2
  fix_owner; exit 1
fi
sleep 1

if [ "$MONITOR" -eq 1 ]; then
  MON_T=$((DURACAO + 3))
  sel bulk && MON_T=$((BULK_T + 3))
  echo "   monitor: séries do $NO_GARGALO em $OUT/monitor/ (parado no fim da medição)"
  python3 "$MON_COLETOR" --vcmd "$SESS" --no "$NO_GARGALO" -t "$MON_T" -i "$MONITOR_INTERVALO"      -o "$OUT/monitor" </dev/null >"$OUT/monitor.log" 2>&1 &
  MON_PID=$!
fi

if sel bulk; then
  echo "2) Bulk a enviar ($BULK_T s, $BULK_FLUXOS fluxo(s); as outras classes começam daqui a $BULK_AVANCO s)..."
  no "$NO_BULK" bash "$SCRIPT_DIR/bulk.sh" -t "$BULK_T" -s "$SERVER_IP" -p "$BULK_PORT" -b "$BULK_RATE" -P "$BULK_FLUXOS" \
     -o "$OUT/bulk.json" </dev/null 2>"$OUT/bulk.log" &
  PIDS[bulk]=$!
  sleep "$BULK_AVANCO"
fi

MED="${SEL[*]:-}"
[ "$COM_SONDAS" -eq 1 ] && MED="${MED:+$MED + }sondas ${SONDAS[*]}"
[ "$PING" -eq 1 ] && MED="${MED:+$MED + }ping"
echo "3) Medição ($DURACAO s): $MED"
if [ "$COM_SONDAS" -eq 1 ]; then
  for s in "${SONDAS[@]}"; do
    no "${SONDA_NO[$s]}" python3 "$SCRIPT_DIR/rtt_probe.py" cliente --classe "$s" -s "$SERVER_IP" \
       -p "${SONDA_PORTA[$s]}" -r "$SONDA_TAXA" -l "$SONDA_TAMANHO" -t "$DURACAO" --timeout "$SONDA_TIMEOUT" \
       --csv "$OUT/rtt_$s.csv" --json "$OUT/rtt_$s.json" --vivo "/tmp/qsi-rtt/vivo_$s.json" </dev/null 2>"$OUT/rtt_$s.log" &
    PIDS[rtt_$s]=$!
  done
fi
if sel voip; then
  no "$NO_VOIP" bash "$SCRIPT_DIR/voip.sh" -t "$DURACAO" -s "$SERVER_IP" -p "$VOIP_PORT" \
     -b "$VOIP_RATE" -l "$VOIP_LEN" -o "$OUT/voip.json" </dev/null 2>"$OUT/voip.log" &
  PIDS[voip]=$!
fi
if sel video; then
  no "$NO_VIDEO" bash "$SCRIPT_DIR/video.sh" -t "$DURACAO" -s "$SERVER_IP" -p "$VIDEO_PORT" \
     -b "$VIDEO_RATE" -l "$VIDEO_LEN" -o "$OUT/video.json" </dev/null 2>"$OUT/video.log" &
  PIDS[video]=$!
fi
if [ "$PING" -eq 1 ]; then
  no "$NO_VOIP" ping -D -i "$PING_INTERVALO" -c "$PING_N" "$SERVER_IP" </dev/null >"$OUT/ping.txt" 2>&1 &
  PIDS[ping]=$!
fi
if [ "$INTRUSO" -eq 1 ]; then
  sleep "$INTRUSO_ATRASO"
  echo "4) Intruso a tentar serviços não autorizados..."
  no "$NO_INTRUSO" bash "$SCRIPT_DIR/intruso.sh" -s "$SERVER_IP" </dev/null >"$OUT/intruso.txt" 2>&1 &
  PIDS[intruso]=$!
fi

ESPERA=$DURACAO
[ "$COM_SONDAS" -eq 1 ] && ESPERA=$((DURACAO + SONDA_TIMEOUT))
if sel bulk && [ "$((DURACAO + BULK_FOLGA))" -gt "$ESPERA" ]; then ESPERA=$((DURACAO + BULK_FOLGA)); fi
echo "   à espera que terminem (~$ESPERA s)..."
declare -A RC=()
N_ERR=0
for k in "${!PIDS[@]}"; do
  if wait "${PIDS[$k]}"; then RC[$k]=0; else RC[$k]=$?; N_ERR=$((N_ERR + 1)); fi
done
if [ -n "$MON_PID" ]; then
  # o coletor grava à medida; o SIGTERM só fecha os ficheiros e escreve o resumo
  kill -TERM "$MON_PID" 2>/dev/null || true
  wait "$MON_PID" 2>/dev/null || echo "[AVISO] o coletor do monitor terminou com erro (ver $OUT/monitor.log)" >&2
  MON_PID=""
fi
trap - INT TERM

# ------------------------------- Resumo -------------------------------------
resumo() {
  echo "===== Resumo ($STAMP${ETIQUETA:+, $ETIQUETA}) — tbf do gargalo: $TBF_ESTADO ====="
  for k in "${!RC[@]}"; do
    [ "${RC[$k]}" -eq 0 ] || echo "[FALHA] $k terminou com código ${RC[$k]} (ver $OUT/$k.log ou $k.json)"
  done
  local jsons=()
  for c in voip video bulk; do sel "$c" && jsons+=("$c"); done
  if [ "${#jsons[@]}" -gt 0 ]; then
    if command -v python3 >/dev/null 2>&1; then
      python3 - "$OUT" "${jsons[@]}" <<'PY'
import json, os, sys
out = sys.argv[1]
for c in sys.argv[2:]:
    f = os.path.join(out, c + ".json")
    try:
        with open(f) as fh:
            d = json.load(fh)
    except Exception as e:
        print(f"{c:6s} sem JSON válido ({e})")
        continue
    if "error" in d:
        print(f"{c:6s} erro do iperf3: {d['error']}")
        continue
    end = d.get("end", {})
    if c == "bulk":
        s, r = end.get("sum_sent", {}), end.get("sum_received", {})
        print(f"{c:6s} TCP  enviado {s.get('bits_per_second', 0)/1e6:7.2f} Mbit/s  "
              f"recebido {r.get('bits_per_second', 0)/1e6:7.2f} Mbit/s  "
              f"retransmissões {s.get('retransmits', '?')}")
    else:
        s = end.get("sum", {})
        print(f"{c:6s} UDP  {s.get('bits_per_second', 0)/1e6:7.3f} Mbit/s  "
              f"jitter {s.get('jitter_ms', float('nan')):7.3f} ms  "
              f"perda {s.get('lost_packets', '?')}/{s.get('packets', '?')} "
              f"({s.get('lost_percent', float('nan')):.2f} %)")
PY
    else
      echo "(python3 não encontrado: ver os ficheiros JSON em $OUT)"
    fi
  fi
  if [ "$COM_SONDAS" -eq 1 ]; then
    if command -v python3 >/dev/null 2>&1; then
      python3 - "$OUT" "${SONDAS[@]}" <<'PY'
import json, os, sys
out = sys.argv[1]
fmt = lambda x: "      -" if x is None else "%7.3f" % x
for c in sys.argv[2:]:
    p = os.path.join(out, "rtt_%s.json" % c)
    try:
        with open(p) as fh:
            d = json.load(fh)
    except Exception as e:
        print(f"sonda {c:4s} sem JSON válido ({e}; ver rtt_{c}.log)")
        continue
    r = d.get("rtt_ms", {})
    print(f"sonda {c:4s} {d.get('porta')}/udp ({d.get('origem')})  RTT p50 {fmt(r.get('p50'))} ms  "
          f"p95 {fmt(r.get('p95'))} ms  jitter {fmt(d.get('jitter_ms'))} ms  "
          f"perda {d.get('perdidos')}/{d.get('enviados')} ({d.get('perda_pct')} %)")
PY
    else
      echo "(python3 não encontrado: ver os ficheiros rtt_*.json em $OUT)"
    fi
  fi
  if [ "$PING" -eq 1 ]; then
    echo "ping   (ICMP, BE; diagnóstico) $(grep -E 'packet loss' "$OUT/ping.txt" || echo 'sem estatísticas')"
    echo "       $(grep -E '^(rtt|round-trip)' "$OUT/ping.txt" || true)"
  fi
  if [ "$INTRUSO" -eq 1 ]; then
    echo "intruso $(grep -E '^=== Resumo' "$OUT/intruso.txt" || echo 'sem resumo (ver intruso.txt)')"
  fi
  if [ "$MONITOR" -eq 1 ]; then
    if [ -f "$OUT/monitor/resumo.txt" ]; then
      grep -E '^(Amostras|Média|tbf)' "$OUT/monitor/resumo.txt" | sed 's/^/monitor R4 /'
    else
      echo "monitor R4 sem resumo (ver monitor.log)"
    fi
  fi
}

echo
resumo | tee "$OUT/resumo.txt"
echo
echo "Resultados completos em $OUT"
fix_owner
[ "$N_ERR" -eq 0 ] || exit 1
exit 0
