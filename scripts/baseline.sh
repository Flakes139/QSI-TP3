#!/usr/bin/env bash
# =============================================================================
# baseline.sh — Experiência baseline (sem QoS), passos 6 e 7, e experiência com
#               a cadeia de QoS ativa (--com-qos, passo 18)
#
# Corre num terminal normal da VM, FORA dos nós, com a sessão do CORE em Start
# (~40 s depois do Start, para o OSPF convergir). Usa `vcmd` e os scripts de
# `scripts/` e `traffic/`. Sequência:
#   1) verifica a sessão CORE (nós presentes, PC-VoIP chega ao Servidor por ping)
#   2) aplica o tbf do gargalo (scripts/bottleneck.sh, que zera os contadores)
#      e grava `bottleneck.sh --show` antes (tbf_antes.txt), depois de cada
#      repetição (tbf_rK.txt, contadores cumulativos) e no fim (tbf_depois.txt)
#   3) garante que nenhuma VNF está ativa: R1 sem a cadeia QOS_FW da firewall
#      (passo 11, vnfs/firewall/) ligada à FORWARD e sem regras filter FORWARD
#      além de ACCEPT (e política ACCEPT), R2 sem regras na tabela mangle, R3
#      eth1 sem qdisc de QoS (htb, ingress, ...). Se houver, aborta (ou só
#      avisa com --forcar). O monitor do R4 (passo 14, cadeia QOS_MON na
#      mangle do R4, só regras de contagem com alvo RETURN, e o exporter) NÃO
#      altera o tráfego: é permitido e fica registado como aviso no meta.txt;
#      outras regras na mangle do R4 contam como VNF ativa
#   4) arranca os servidores no Servidor (traffic/servidor.sh)
#   5) corre traffic/run.sh N vezes (todas as classes + 3 sondas de RTT,
#      --etiqueta baseline_rK, --saida <pasta>/rK), com PAUSA s entre
#      repetições para a fila do tbf esvaziar e o TCP fechar
#   6) resumo agregado por classe (média e desvio entre repetições) com
#      scripts/baseline_resumo.py
#
# Modo --com-qos (passo 18; scripts/experiencia_qos.sh é um atalho para ele):
# exatamente a mesma experiência (mesmas cargas, portas, sondas, duração e
# pausas, para a comparação ser justa), com estas diferenças:
#   3) em vez de exigir VNFs inativas, ativa a cadeia R1 -> R2 -> R3 -> R4 com
#      scripts/cadeia.sh ativar, confirma-a com cadeia.sh estado (aborta se
#      não ficarem as 4 ativas) e confirma pela mesma verificação que R1, R2 e
#      R3 estão ativos (vnfs.txt)
#   5) o run.sh corre com --monitor (séries do R4 em rK/monitor/) e, além do
#      tbf do R4, grava `tc -s qdisc/class/filter` da eth1 do R3 antes das
#      repetições (tc_r3_antes.txt) e depois de cada uma (tc_r3_rK.txt; o
#      "antes" da repetição K é o "depois" da K-1, porque na pausa não há
#      tráfego): descartes do police AF41 e de cada classe htb
#   no fim grava cadeia.sh estado (cadeia_estado_depois.txt), DESATIVA a
#      cadeia (também em erro ou Ctrl-C, por trap; --manter para a deixar
#      ativa), faz o resumo e a comparação com a baseline mais recente do mesmo
#      cenário em experiments/baseline/ (ou --baseline DIR):
#      analysis/analisar.py --comparar -> <pasta>/comparacao/ (CSV e PNG) e
#      scripts/comparar_qos.py -> <pasta>/comparacao/tabela.md
#   Resultados em experiments/qos/<AAAAMMDD_HHMMSS>/ (mesma estrutura).
#
# Cenários (iguais nos dois modos, para comparar baseline e QoS do mesmo cenário):
#   normal (omissão)  VoIP 100 kbit/s, vídeo 5 Mbit/s, 1 fluxo bulk TCP
#   --agressivo       vídeo a AGR_VIDEO (acima do contrato de 5 Mbit/s do police)
#                     e AGR_BULK_FLUXOS fluxos bulk (passo 17); pasta <data>_agressivo
#   --rapido          RAPIDO_N x RAPIDO_T s sem pausa, para validar antes da
#                     experiência longa; pasta <data>_rapido (nunca é escolhida
#                     como baseline de referência)
#
# Resultados em experiments/baseline/<AAAAMMDD_HHMMSS>/ (pasta resolvida a
# partir da localização deste script):
#   meta.txt          data, sessão, commit, versões (kernel, iperf3, python3, tc,
#                     CORE), parâmetros, estado das VNFs e tc show
#   vnfs.txt          iptables/tc dos nós R1, R2, R3 e mangle do R4 (prova de que não há QoS)
#   tbf_aplicar.txt, tbf_antes.txt, tbf_r1.txt ... tbf_depois.txt
#   servidor.txt      saída do servidor.sh
#   r1/, r2/, ...     uma pasta por repetição (saída do run.sh: voip.json,
#                     video.json, bulk.json, rtt_*.csv/.json, meta.txt, resumo.txt)
#   resumo.txt, agregado.json   resumo agregado
#   baseline.log      tudo o que apareceu no ecrã
# Os ficheiros passam a pertencer a $SUDO_USER (na pasta partilhada vboxsf o
# chown não tem efeito, o que não é problema).
#
# Como se executa (o repositório na VM está em /home/core/qsi e também em
# /media/sf_QSI-TP3; qualquer dos dois serve):
#   sudo bash /home/core/qsi/scripts/baseline.sh               # 3 x 60 s
#   sudo bash /home/core/qsi/scripts/baseline.sh -n 5 -t 30    # 5 repetições de 30 s
#   sudo bash /home/core/qsi/scripts/baseline.sh --intruso     # com o PC-Intruso em cada repetição
#   sudo bash /home/core/qsi/scripts/baseline.sh --forcar      # mesmo com VNFs ativas (só avisa)
#   sudo bash /home/core/qsi/scripts/baseline.sh --agressivo   # baseline do cenário agressivo
#   sudo bash /home/core/qsi/scripts/baseline.sh --com-qos     # = scripts/experiencia_qos.sh
#
# Opções:
#   -n | --repeticoes N   número de repetições (omissão: REPETICOES)
#   -t | --duracao SEG    duração de cada medição (omissão: DURACAO)
#   -p | --pausa SEG      pausa entre repetições (omissão: PAUSA)
#   --intruso             corre também o traffic/intruso.sh em cada repetição
#   --forcar              continua mesmo que encontre VNFs ativas (fica registado)
#   --nao-aplicar-tbf     não aplica o tbf: só verifica que existe (aborta se faltar)
#   --sessao DIR          diretório da sessão CORE (omissão: o /tmp/pycore.* mais recente)
#   --saida DIR           grava os resultados em DIR (criada se não existir) em vez de
#                         experiments/baseline/<AAAAMMDD_HHMMSS>/ (usado por testes/)
#   --rapido              ensaio curto: RAPIDO_N repetição de RAPIDO_T s, sem pausa
#                         (-n/-t/-p dados explicitamente têm prioridade)
#   --agressivo           cenário agressivo (ver acima)
#   --com-qos             experiência com a cadeia de QoS ativa (passo 18)
#   --manter              (--com-qos) não desativa a cadeia no fim
#   --baseline DIR        (--com-qos) baseline de referência para a comparação
#   --sem-comparacao      (--com-qos) não gera comparacao/
#   --motor M             (--com-qos) motor do classificador do R2: bytes (omissão) ou scapy
#   -h | --help           esta ajuda
#
# Código de saída: 0 se todas as repetições terminarem sem erro, 1 se alguma
# falhar, 2 em erro de utilização ou de ambiente (com --com-qos: também se a
# cadeia não ativar), 3 se houver VNFs ativas (sem --forcar e sem --com-qos).
# A comparação final só avisa se falhar (não muda o código de saída).
# =============================================================================
set -euo pipefail

# ------------------------------- Parâmetros ---------------------------------
REPETICOES=3                      # metodologia da proposta: pelo menos 3 repetições
DURACAO=60                        # s de medição por repetição (proposta: 60 s)
PAUSA=15                          # s entre repetições (fila do tbf vazia, TCP fechado)
ETIQUETA="baseline"               # etiqueta de cada repetição: baseline_r1, baseline_r2, ...
SERVER_IP="10.0.2.10"
NO_SERVIDOR="Servidor"
NO_FW="R1-Firewall"
FW_CADEIA="QOS_FW"                # cadeia da firewall do passo 11 (vnfs/firewall/firewall.sh)
NO_CLS="R2-Classifier"
NO_POL="R3-Policer";  IF_POL="eth1"
NO_GARGALO="R4-Monitor"; IF_GARGALO="eth1"
MON_CADEIA="QOS_MON"              # cadeia de contagem do monitor do R4 (vnfs/monitor/monitor.sh)
NOS_PCS=("PC-VoIP" "PC-Video" "PC-Bulk")
NO_INTRUSO="PC-Intruso"
NO_PING="PC-VoIP"                 # nó usado para verificar a conectividade
# qdiscs que indicam o policer/escalonador do R3 ativo (passo 13)
QDISC_QOS_RE='^qdisc (htb|hfsc|prio|cbq|drr|ets|tbf|netem|ingress|clsact)( |$)'
ETIQUETA_QOS="qos"                # etiqueta das repetições com --com-qos: qos_r1, ...
MOTOR="bytes"                     # motor do classificador do R2 com --com-qos
RAPIDO_N=1; RAPIDO_T=20; RAPIDO_P=0   # --rapido
AGR_VIDEO="7M"                    # --agressivo: vídeo acima do contrato (police a 5300kbit)
AGR_BULK_FLUXOS=2                 # --agressivo: fluxos TCP do bulk
# ----------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_BASE="$REPO_ROOT/experiments/baseline"
BOTTLENECK="$SCRIPT_DIR/bottleneck.sh"
RUN="$REPO_ROOT/traffic/run.sh"
SERVIDOR_SH="$REPO_ROOT/traffic/servidor.sh"
RESUMO_PY="$SCRIPT_DIR/baseline_resumo.py"
CADEIA="$SCRIPT_DIR/cadeia.sh"
COMPARAR_PY="$SCRIPT_DIR/comparar_qos.py"
ANALISAR="$REPO_ROOT/analysis/analisar.py"

INTRUSO=0
FORCAR=0
APLICAR_TBF=1
SESS=""
SAIDA=""
QOS=0
MANTER=0
COMPARAR=1
BASELINE_REF=""
RAPIDO=0
AGRESSIVO=0
N_DADO=0; T_DADO=0; P_DADO=0
CADEIA_ATIVADA=0                  # 1 depois de tentar ativar a cadeia (o trap desativa-a)

usage() { awk 'NR>2 && /^# =+$/ {exit} NR>2 {sub(/^# ?/, ""); print}' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    -n|--repeticoes)  REPETICOES="${2:?falta o número de repetições}"; N_DADO=1; shift 2 ;;
    -t|--duracao)     DURACAO="${2:?falta a duração}"; T_DADO=1; shift 2 ;;
    -p|--pausa)       PAUSA="${2:?falta a pausa}"; P_DADO=1; shift 2 ;;
    --rapido)         RAPIDO=1; shift ;;
    --agressivo)      AGRESSIVO=1; shift ;;
    --com-qos)        QOS=1; shift ;;
    --manter)         MANTER=1; shift ;;
    --baseline)       BASELINE_REF="${2:?falta a pasta da baseline}"; shift 2 ;;
    --sem-comparacao) COMPARAR=0; shift ;;
    --motor)          MOTOR="${2:?falta o motor}"; shift 2 ;;
    --intruso)        INTRUSO=1; shift ;;
    --forcar)         FORCAR=1; shift ;;
    --nao-aplicar-tbf) APLICAR_TBF=0; shift ;;
    --sessao)         SESS="${2:?falta o diretório da sessão}"; shift 2 ;;
    --saida)          SAIDA="${2:?falta o diretório de saída}"; shift 2 ;;
    -h|--help)        usage; exit 0 ;;
    *) echo "Opção desconhecida: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ "$RAPIDO" -eq 1 ]; then
  [ "$N_DADO" -eq 1 ] || REPETICOES=$RAPIDO_N
  [ "$T_DADO" -eq 1 ] || DURACAO=$RAPIDO_T
  [ "$P_DADO" -eq 1 ] || PAUSA=$RAPIDO_P
fi
if [ "$QOS" -eq 0 ] && { [ "$MANTER" -eq 1 ] || [ -n "$BASELINE_REF" ]; }; then
  echo "--manter e --baseline só fazem sentido com --com-qos" >&2; exit 2
fi
if [ -n "$BASELINE_REF" ]; then
  [ -d "$BASELINE_REF" ] || { echo "Baseline de referência não existe: $BASELINE_REF" >&2; exit 2; }
  BASELINE_REF="$(cd "$BASELINE_REF" && pwd)"
fi
case "$MOTOR" in bytes|scapy) ;; *) echo "Motor inválido: $MOTOR (bytes ou scapy)" >&2; exit 2 ;; esac
if [ "$QOS" -eq 1 ]; then
  OUT_BASE="$REPO_ROOT/experiments/qos"
  ETIQUETA="$ETIQUETA_QOS"
fi
SUFIXO=""
[ "$AGRESSIVO" -eq 1 ] && SUFIXO="${SUFIXO}_agressivo"
[ "$RAPIDO" -eq 1 ] && SUFIXO="${SUFIXO}_rapido"
CENARIO="normal (vídeo 5M, 1 fluxo bulk)"
[ "$AGRESSIVO" -eq 1 ] && CENARIO="agressivo (vídeo $AGR_VIDEO, $AGR_BULK_FLUXOS fluxos bulk)"

inteiro() { [[ "$1" =~ ^[0-9]+$ ]]; }
inteiro "$REPETICOES" && [ "$REPETICOES" -ge 1 ] || { echo "Número de repetições inválido: $REPETICOES" >&2; exit 2; }
inteiro "$DURACAO" && [ "$DURACAO" -ge 1 ] || { echo "Duração inválida: $DURACAO" >&2; exit 2; }
inteiro "$PAUSA" || { echo "Pausa inválida: $PAUSA" >&2; exit 2; }

# ------------------------- 1) Ambiente e sessão -----------------------------
if [ "$EUID" -ne 0 ]; then
  echo "É preciso root para usar o vcmd: sudo bash $0" >&2; exit 2
fi
command -v vcmd >/dev/null 2>&1 || { echo "vcmd não encontrado (correr na VM do CORE, fora dos nós)." >&2; exit 2; }
FICHEIROS=("$BOTTLENECK" "$RUN" "$SERVIDOR_SH" "$RESUMO_PY")
[ "$QOS" -eq 1 ] && FICHEIROS+=("$CADEIA" "$COMPARAR_PY" "$ANALISAR")
for f in "${FICHEIROS[@]}"; do
  [ -f "$f" ] || { echo "Ficheiro em falta: $f" >&2; exit 2; }
done
if [ -z "$SESS" ]; then
  SESS=$(ls -d /tmp/pycore.* 2>/dev/null | sort -t. -k2 -n | tail -1 || true)
fi
if [ -z "$SESS" ] || [ ! -d "$SESS" ]; then
  echo "Nenhuma sessão CORE ativa encontrada (carregue em Start ou use --sessao)." >&2; exit 2
fi
NOS=("$NO_SERVIDOR" "$NO_FW" "$NO_CLS" "$NO_POL" "$NO_GARGALO" "${NOS_PCS[@]}")
[ "$INTRUSO" -eq 1 ] && NOS+=("$NO_INTRUSO")
for n in "${NOS[@]}"; do
  [ -S "$SESS/$n" ] || { echo "Nó $n não encontrado na sessão ($SESS/$n)." >&2; exit 2; }
done

# LC_ALL=C: no locale pt_PT o ping rejeita "-i 0.2" (espera vírgula) e traduz o output
no() { local n="$1"; shift; vcmd -c "$SESS/$n" -- env LC_ALL=C "$@"; }

STAMP="$(date +%Y%m%d_%H%M%S)"
if [ -n "$SAIDA" ]; then
  mkdir -p "$SAIDA"
  OUT="$(cd "$SAIDA" && pwd)"
  OUT_BASE="$(dirname "$OUT")"
else
  OUT="$OUT_BASE/$STAMP$SUFIXO"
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
# Termina com uma mensagem e o código dado, deixando os ficheiros com o dono certo
abortar() { local rc="$1"; shift; echo "[ABORTADO] $*" >&2; fix_owner; exit "$rc"; }

# Tudo o que aparece no ecrã fica também em baseline.log
exec > >(tee -a "$OUT/baseline.log") 2>&1

# Desativa a cadeia de QoS (--com-qos), se foi ativada e não há --manter.
# Também corre no trap EXIT: em erro, abortar ou Ctrl-C a cadeia não fica ativa.
desativar_cadeia() {
  [ "$CADEIA_ATIVADA" -eq 1 ] || return 0
  CADEIA_ATIVADA=0
  if [ "$MANTER" -eq 1 ]; then
    echo "[AVISO] --manter: a cadeia de QoS continua ativa (desativar: sudo bash $CADEIA desativar)" 2>/dev/null || true
    return 0
  fi
  echo "A desativar a cadeia de QoS (R4 -> R1)..." 2>/dev/null || true
  if bash "$CADEIA" desativar --sessao "$SESS" </dev/null >"$OUT/cadeia_desativar.txt" 2>&1; then
    echo "   [OK] cadeia desativada (ver cadeia_desativar.txt)" 2>/dev/null || true
  else
    echo "   [FALHA] cadeia.sh desativar falhou: correr sudo bash $CADEIA desativar" 2>/dev/null || true
  fi
}
ao_sair() {
  local rc=$?
  # o tee do log pode ter morrido com o Ctrl-C: ignorar SIGPIPE e um 2.º Ctrl-C durante a limpeza
  trap '' INT TERM PIPE
  set +e
  desativar_cadeia
  fix_owner
  exit "$rc"
}
trap ao_sair EXIT
trap 'trap "" PIPE; echo 2>/dev/null; echo "Interrompido (a repetição em curso é parada pelo run.sh)." >&2 2>/dev/null; exit 130' INT TERM

if [ "$QOS" -eq 1 ]; then
  echo "Experiência COM QoS (cadeia R1 -> R2 -> R3 -> R4) — sessão: $SESS"
else
  echo "Baseline sem QoS — sessão: $SESS"
fi
echo "Resultados: $OUT"
echo "Repetições: $REPETICOES x $DURACAO s, pausa $PAUSA s$([ "$INTRUSO" -eq 1 ] && echo ', com intruso')"
echo "Cenário:    $CENARIO"
echo

echo "1) Sessão: conectividade $NO_PING -> $SERVER_IP..."
if no "$NO_PING" ping -c 3 -W 2 "$SERVER_IP" </dev/null >"$OUT/ping_inicial.txt" 2>&1; then
  echo "   [OK] $(grep -E 'packet loss' "$OUT/ping_inicial.txt" || true)"
else
  sed 's/^/   /' "$OUT/ping_inicial.txt"
  abortar 2 "$NO_PING não chega ao Servidor (o OSPF já convergiu? esperar ~40 s depois do Start)."
fi

# ---------------------------- 2) Gargalo (tbf) ------------------------------
TBF_RE='^ *qdisc tbf [0-9a-f]*: root.*rate (10Mbit|10000Kbit|10000000bit)([^0-9]|$)'
if [ "$APLICAR_TBF" -eq 1 ]; then
  echo "2) Gargalo: a aplicar o tbf no $NO_GARGALO $IF_GARGALO (zera os contadores)..."
  bash "$BOTTLENECK" --sessao "$SESS" </dev/null >"$OUT/tbf_aplicar.txt" 2>&1 \
    || { sed 's/^/   /' "$OUT/tbf_aplicar.txt"; abortar 2 "bottleneck.sh falhou (ver $OUT/tbf_aplicar.txt)."; }
else
  echo "2) Gargalo: a verificar o tbf no $NO_GARGALO $IF_GARGALO (--nao-aplicar-tbf)..."
fi
bash "$BOTTLENECK" --sessao "$SESS" --show </dev/null >"$OUT/tbf_antes.txt" 2>&1 || true
if grep -Eq "$TBF_RE" "$OUT/tbf_antes.txt"; then
  echo "   [OK] $(grep -E '^ *qdisc tbf' "$OUT/tbf_antes.txt" | sed 's/^ *//')"
else
  sed 's/^/   /' "$OUT/tbf_antes.txt"
  abortar 2 "sem tbf de 10 Mbit/s na $IF_GARGALO do $NO_GARGALO: correr sudo bash $BOTTLENECK"
fi

# ------------------------------ 3) VNFs -------------------------------------
if [ "$QOS" -eq 1 ]; then
  echo "3) Cadeia de QoS: a ativar R1 -> R2 -> R3 -> R4 (scripts/cadeia.sh, motor $MOTOR)..."
  CADEIA_ATIVADA=1
  if ! bash "$CADEIA" ativar --sessao "$SESS" --motor "$MOTOR" </dev/null >"$OUT/cadeia_ativar.txt" 2>&1; then
    tail -15 "$OUT/cadeia_ativar.txt" | sed 's/^/   /'
    abortar 2 "a cadeia não ativou (ver $OUT/cadeia_ativar.txt)."
  fi
  echo "   $(tail -1 "$OUT/cadeia_ativar.txt")"
  if ! bash "$CADEIA" estado --sessao "$SESS" </dev/null >"$OUT/cadeia_estado_antes.txt" 2>&1; then
    sed -n '/== Resumo da cadeia/,$p' "$OUT/cadeia_estado_antes.txt" | sed 's/^/   /'
    abortar 2 "nem todas as VNFs ficaram ativas (ver $OUT/cadeia_estado_antes.txt)."
  fi
  sed -n '/== Resumo da cadeia/,$p' "$OUT/cadeia_estado_antes.txt" | sed '1d; s/^ */   [OK] /'
  echo "3b) VNFs: confirmação pela verificação da baseline (esperado: R1, R2 e R3 [ATIVA], R4 com o monitor)..."
else
  echo "3) VNFs: a confirmar que não há QoS ativa (R1, R2, R3; no R4 o monitor só conta)..."
fi
N_VNF=0
VNF_ESTADO=()
vnf_problema() { N_VNF=$((N_VNF + 1)); VNF_ESTADO+=("ATIVA: $1"); echo "   [ATIVA] $1"; }
vnf_ok() { VNF_ESTADO+=("ok: $1"); echo "   [OK] $1"; }
vnf_aviso() { VNF_ESTADO+=("aviso: $1"); echo "   [AVISO] $1"; }
: >"$OUT/vnfs.txt"

# R1: sem a cadeia QOS_FW (firewall do passo 11) ligada à FORWARD, e filter
# FORWARD só com política ACCEPT e regras -j ACCEPT
if R1_FW="$(no "$NO_FW" iptables -S </dev/null 2>&1)"; then
  { echo "== $NO_FW: iptables -S (tabela filter)"; echo "$R1_FW"; echo; } >>"$OUT/vnfs.txt"
  R1_POL="$(grep -E '^-P FORWARD ' <<<"$R1_FW" | awk '{print $3}' || true)"
  R1_REGRAS="$(grep -E '^-A FORWARD ' <<<"$R1_FW" | grep -Ev -- ' -j ACCEPT$' || true)"
  R1_CADEIAS="$(grep -E "^-N ${FW_CADEIA}" <<<"$R1_FW" | awk '{print $2}' | tr '\n' ' ' || true)"
  if grep -Eq -- "^-A FORWARD (.* )?-j ${FW_CADEIA}( |\$)" <<<"$R1_FW"; then
    vnf_problema "$NO_FW: cadeia $FW_CADEIA ligada à FORWARD (firewall do passo 11 ativa; desativar com vnfs/firewall/desativar.sh)"
  elif [ "${R1_POL:-ACCEPT}" != "ACCEPT" ]; then
    vnf_problema "$NO_FW: política FORWARD = $R1_POL (firewall do passo 11?)"
  elif [ -n "$R1_REGRAS" ]; then
    vnf_problema "$NO_FW: $(wc -l <<<"$R1_REGRAS") regra(s) FORWARD além de ACCEPT (firewall do passo 11?)"
  elif [ -n "$R1_CADEIAS" ]; then
    vnf_aviso "$NO_FW: cadeia(s) ${R1_CADEIAS}presentes mas não ligadas à FORWARD (sem efeito; limpar com vnfs/firewall/desativar.sh)"
  else
    vnf_ok "$NO_FW: filter FORWARD só com ACCEPT, sem a cadeia $FW_CADEIA"
  fi
else
  { echo "== $NO_FW: iptables -S (falhou)"; echo "$R1_FW"; echo; } >>"$OUT/vnfs.txt"
  vnf_aviso "$NO_FW: não foi possível ler o iptables ($R1_FW)"
fi

# R2: tabela mangle sem regras
if R2_MG="$(no "$NO_CLS" iptables -t mangle -S </dev/null 2>&1)"; then
  { echo "== $NO_CLS: iptables -t mangle -S"; echo "$R2_MG"; echo; } >>"$OUT/vnfs.txt"
  R2_REGRAS="$(grep -E '^-A ' <<<"$R2_MG" || true)"
  if [ -n "$R2_REGRAS" ]; then
    vnf_problema "$NO_CLS: $(wc -l <<<"$R2_REGRAS") regra(s) na tabela mangle (classificador do passo 12?)"
  else
    vnf_ok "$NO_CLS: tabela mangle vazia (sem marcação DSCP)"
  fi
else
  { echo "== $NO_CLS: iptables -t mangle -S (falhou)"; echo "$R2_MG"; echo; } >>"$OUT/vnfs.txt"
  vnf_aviso "$NO_CLS: não foi possível ler o iptables ($R2_MG)"
fi

# R3: eth1 sem qdisc de QoS
R3_QD="$(no "$NO_POL" tc qdisc show dev "$IF_POL" </dev/null 2>&1 || true)"
{ echo "== $NO_POL: tc qdisc show dev $IF_POL"; echo "$R3_QD"; echo; } >>"$OUT/vnfs.txt"
R3_QOS="$(grep -E "$QDISC_QOS_RE" <<<"$R3_QD" || true)"
if [ -n "$R3_QOS" ]; then
  vnf_problema "$NO_POL $IF_POL: $(head -1 <<<"$R3_QOS" | awk '{print $2}') presente (policer/escalonador do passo 13; desativar com vnfs/policer/desativar.sh)"
else
  vnf_ok "$NO_POL $IF_POL: sem qdisc de QoS ($(head -1 <<<"$R3_QD" | awk '{print $2}'))"
fi

# R4: o monitor (passo 14) só conta (cadeia QOS_MON, alvo RETURN): permitido, com aviso.
# Qualquer outra regra na mangle do R4 conta como VNF ativa.
if R4_MG="$(no "$NO_GARGALO" iptables -t mangle -S </dev/null 2>&1)"; then
  { echo "== $NO_GARGALO: iptables -t mangle -S"; echo "$R4_MG"; echo; } >>"$OUT/vnfs.txt"
  R4_OUTRAS="$(grep -E '^-A ' <<<"$R4_MG" | grep -Ev -- "^-A ${MON_CADEIA} .* -j RETURN\$|^-A FORWARD (.* )?-j ${MON_CADEIA}\$" || true)"
  if [ -n "$R4_OUTRAS" ]; then
    vnf_problema "$NO_GARGALO: $(wc -l <<<"$R4_OUTRAS") regra(s) na mangle que não são de contagem do monitor"
  elif grep -Eq -- "^-N ${MON_CADEIA}\$" <<<"$R4_MG"; then
    vnf_aviso "$NO_GARGALO: monitor do passo 14 ativo (só contagem, alvo RETURN; não altera o tráfego, permitido)"
  else
    vnf_ok "$NO_GARGALO: mangle sem regras (monitor inativo)"
  fi
else
  { echo "== $NO_GARGALO: iptables -t mangle -S (falhou)"; echo "$R4_MG"; echo; } >>"$OUT/vnfs.txt"
  vnf_aviso "$NO_GARGALO: não foi possível ler o iptables ($R4_MG)"
fi

if [ "$QOS" -eq 1 ]; then
  [ "$N_VNF" -ge 3 ] || abortar 2 "esperadas 3 VNFs ativas em R1, R2 e R3, encontradas $N_VNF (ver $OUT/vnfs.txt)."
elif [ "$N_VNF" -gt 0 ]; then
  if [ "$FORCAR" -eq 1 ]; then
    echo "   [AVISO] $N_VNF VNF(s) ativa(s), a continuar por causa de --forcar (registado no meta.txt)."
  else
    abortar 3 "$N_VNF VNF(s) ativa(s): a baseline tem de ser sem QoS. Desativar as VNFs (ou --forcar). Detalhe em $OUT/vnfs.txt"
  fi
fi

# ------------------------------- meta.txt -----------------------------------
versao() { "$@" 2>&1 | head -1 || true; }
# alterações locais por commitar? (git diff: 0 = não, 1 = sim, outro = não foi possível saber)
alteracoes() {
  local rc=0
  git -C "$REPO_ROOT" diff --quiet HEAD 2>/dev/null || rc=$?
  case "$rc" in 0) ;; 1) echo " (com alterações locais)" ;; *) echo " (estado do git desconhecido)" ;; esac
}
{
  if [ "$QOS" -eq 1 ]; then
    echo "Experiência:    com QoS (cadeia R1 -> R2 -> R3 -> R4), passo 18"
    echo "Modo:           qos"
    echo "Motor R2:       $MOTOR"
    echo "Manter cadeia:  $([ "$MANTER" -eq 1 ] && echo 'sim (--manter)' || echo 'não (desativada no fim)')"
  else
    echo "Experiência:    baseline (sem QoS), passos 6 e 7"
    echo "Modo:           baseline"
  fi
  echo "Cenário:        $CENARIO"
  echo "Data:           $(date '+%Y-%m-%d %H:%M:%S')"
  echo "Sessão:         $SESS"
  echo "Repositório:    $REPO_ROOT"
  echo "Commit:         $(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo '?')$(alteracoes)"
  echo "Kernel:         $(uname -r)"
  echo "CORE:           $(versao core-daemon --version)"
  echo "iperf3:         $(versao no "$NO_SERVIDOR" iperf3 --version)"
  echo "python3:        $(versao no "$NO_SERVIDOR" python3 --version)"
  echo "tc:             $(versao tc -V)"
  echo "Repetições:     $REPETICOES"
  echo "Duração:        $DURACAO s por repetição (bulk começa antes: ver rK/meta.txt)"
  echo "Pausa:          $PAUSA s entre repetições"
  echo "Intruso:        $([ "$INTRUSO" -eq 1 ] && echo sim || echo não)"
  echo "Etiquetas:      ${ETIQUETA}_r1 .. ${ETIQUETA}_r$REPETICOES"
  echo "tbf aplicado:   $([ "$APLICAR_TBF" -eq 1 ] && echo 'sim (bottleneck.sh)' || echo 'não (--nao-aplicar-tbf, só verificado)')"
  echo "--forcar:       $([ "$FORCAR" -eq 1 ] && echo sim || echo não)"
  echo "VNFs:"
  for v in "${VNF_ESTADO[@]}"; do echo "  $v"; done
  echo "tc -s qdisc show dev $IF_GARGALO ($NO_GARGALO), antes:"
  sed 's/^/  /' "$OUT/tbf_antes.txt"
  echo "tc qdisc show dev $IF_POL ($NO_POL):"
  sed 's/^/  /' <<<"${R3_QD:-(vazio)}"
  if [ "$QOS" -eq 1 ]; then
    echo "Cadeia (cadeia.sh estado, antes):"
    sed -n '/== Resumo da cadeia/,$p' "$OUT/cadeia_estado_antes.txt" | sed '1d; s/^ */  /'
  fi
} >"$OUT/meta.txt"

# ---------------------------- 4) Servidor -----------------------------------
echo "4) Servidor: iperf3 e eco das sondas..."
if ! no "$NO_SERVIDOR" bash "$SERVIDOR_SH" </dev/null >"$OUT/servidor.txt" 2>&1; then
  sed 's/^/   /' "$OUT/servidor.txt"
  abortar 2 "os servidores não ficaram à escuta (ver $OUT/servidor.txt)."
fi
sed 's/^/   /' "$OUT/servidor.txt"

# ---------------------------- 5) Repetições ---------------------------------
RUN_ARGS=(-t "$DURACAO" --sessao "$SESS")
[ "$INTRUSO" -eq 1 ] && RUN_ARGS+=(--intruso)
[ "$AGRESSIVO" -eq 1 ] && RUN_ARGS+=(--video-taxa "$AGR_VIDEO" --bulk-fluxos "$AGR_BULK_FLUXOS")
[ "$QOS" -eq 1 ] && RUN_ARGS+=(--monitor)
# contadores do policer/escalonador do R3 (só --com-qos): qdisc, classes htb e filtros com o police
tc_r3() {
  {
    echo "== $NO_POL: tc -s qdisc/class/filter show dev $IF_POL ($(date '+%Y-%m-%d %H:%M:%S'))"
    no "$NO_POL" tc -s qdisc show dev "$IF_POL"
    no "$NO_POL" tc -s class show dev "$IF_POL"
    no "$NO_POL" tc -s filter show dev "$IF_POL"
  } </dev/null >"$1" 2>&1 || true
}
[ "$QOS" -eq 1 ] && tc_r3 "$OUT/tc_r3_antes.txt"
N_ERR=0
for k in $(seq 1 "$REPETICOES"); do
  echo
  echo "5) Repetição $k/$REPETICOES ($(date '+%H:%M:%S'))"
  rc=0
  bash "$RUN" "${RUN_ARGS[@]}" --etiqueta "${ETIQUETA}_r$k" --saida "$OUT/r$k" </dev/null || rc=$?
  if [ "$rc" -ne 0 ]; then
    N_ERR=$((N_ERR + 1))
    echo "[FALHA] repetição $k: run.sh terminou com código $rc (ver $OUT/r$k)"
  fi
  bash "$BOTTLENECK" --sessao "$SESS" --show </dev/null >"$OUT/tbf_r$k.txt" 2>&1 || true
  [ "$QOS" -eq 1 ] && tc_r3 "$OUT/tc_r3_r$k.txt"
  if [ "$k" -lt "$REPETICOES" ] && [ "$PAUSA" -gt 0 ]; then
    echo "   pausa de $PAUSA s (fila do tbf a esvaziar)..."
    sleep "$PAUSA"
  fi
done

bash "$BOTTLENECK" --sessao "$SESS" --show </dev/null >"$OUT/tbf_depois.txt" 2>&1 || true
if [ "$QOS" -eq 1 ]; then
  tc_r3 "$OUT/tc_r3_depois.txt"
  bash "$CADEIA" estado --sessao "$SESS" </dev/null >"$OUT/cadeia_estado_depois.txt" 2>&1 \
    || echo "[AVISO] no fim, nem todas as VNFs estavam ativas (ver $OUT/cadeia_estado_depois.txt)"
  echo
  desativar_cadeia
fi

# ------------------------------ 6) Resumo -----------------------------------
echo
if command -v python3 >/dev/null 2>&1; then
  python3 "$RESUMO_PY" "$OUT" || echo "[AVISO] o resumo agregado falhou (correr: python3 $RESUMO_PY $OUT)"
else
  echo "(python3 não encontrado na VM: correr noutra máquina python3 scripts/baseline_resumo.py $OUT)"
fi

# ------------------- 7) Comparação com a baseline (--com-qos) ----------------
# Baseline de referência: a mais recente em experiments/baseline/ do mesmo cenário
# (com/sem _agressivo), com repetições, e que não seja um ensaio --rapido
escolher_baseline() {
  local d nome
  while IFS= read -r d; do
    d="${d%/}"; nome="$(basename "$d")"
    case "$nome" in *_rapido*) continue ;; esac
    if [ "$AGRESSIVO" -eq 1 ]; then
      case "$nome" in *_agressivo*) ;; *) continue ;; esac
    else
      case "$nome" in *_agressivo*) continue ;; esac
    fi
    compgen -G "$d/r[0-9]*/*.json" >/dev/null || continue
    echo "$d"; return 0
  done < <(ls -1d "$REPO_ROOT"/experiments/baseline/*/ 2>/dev/null | sort -r)
  return 1
}
if [ "$QOS" -eq 1 ] && [ "$COMPARAR" -eq 1 ]; then
  echo
  REF="$BASELINE_REF"
  [ -n "$REF" ] || REF="$(escolher_baseline || true)"
  if [ -z "$REF" ]; then
    echo "[AVISO] sem baseline do cenário '$CENARIO' em $REPO_ROOT/experiments/baseline/: comparação não gerada."
    echo "        Correr a baseline (sudo bash $SCRIPT_DIR/baseline.sh$([ "$AGRESSIVO" -eq 1 ] && echo ' --agressivo')) e depois:"
    echo "        python3 $COMPARAR_PY <baseline> $OUT"
  elif ! command -v python3 >/dev/null 2>&1; then
    echo "[AVISO] python3 não encontrado: comparação não gerada."
  else
    echo "7) Comparação com a baseline $REF -> $OUT/comparacao/"
    echo "Baseline de referência: $REF" >>"$OUT/meta.txt"
    python3 "$ANALISAR" --comparar "baseline=$REF" "qos=$OUT" -o "$OUT/comparacao" </dev/null \
      >"$OUT/comparacao_analisar.txt" 2>&1 \
      && echo "   [OK] gráficos e CSV (ver comparacao_analisar.txt)" \
      || echo "   [AVISO] analisar.py --comparar falhou (ver $OUT/comparacao_analisar.txt)"
    grep -E '^\[AVISO\]' "$OUT/comparacao_analisar.txt" | sed 's/^/   /' || true
    if python3 "$COMPARAR_PY" "$REF" "$OUT" -o "$OUT/comparacao/tabela.md" </dev/null; then
      :
    else
      echo "   [AVISO] comparar_qos.py falhou (correr: python3 $COMPARAR_PY $REF $OUT)"
    fi
  fi
fi
echo
[ "$N_ERR" -eq 0 ] || echo "[FALHA] $N_ERR repetição(ões) com erro."
echo "Resultados completos em $OUT"
trap - INT TERM
fix_owner
[ "$N_ERR" -eq 0 ] || exit 1
exit 0
