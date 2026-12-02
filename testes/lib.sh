#!/usr/bin/env bash
# =============================================================================
# lib.sh — Funções comuns da bateria de testes no CORE (passo 8a)
#
# Não se executa: é carregado (`source`) por cada testes/TXX_*.sh. Corre na VM,
# FORA dos nós, como root (os testes usam `vcmd`).
#
# O que dá a cada teste:
#   - caminhos resolvidos pela localização do ficheiro (REPO_ROOT, TESTES_DIR),
#     seja qual for o diretório atual (/home/core/qsi ou /media/sf_QSI-TP3);
#   - pasta de resultados RES_DIR = experiments/testes/<AAAAMMDD_HHMMSS>/
#     (ou a do ambiente QSI_TESTES_DIR, definida pelo correr_todos.sh), com o
#     output do teste em RES_DIR/<ID>.txt e os dados em RES_DIR/<ID>/;
#   - verificação do ambiente (root, vcmd, python3, sessão CORE, nós) com
#     saída 2 (erro de ambiente) se faltar algo;
#   - ok/falha/aviso/info, comparações numéricas e a linha final
#     `RESULTADO <ID>: PASSOU` | `FALHOU (motivo)` | `ERRO DE AMBIENTE (motivo)`;
#   - limpeza no fim (ao_sair "comando"), também em caso de erro ou Ctrl+C.
#
# Variáveis de ambiente opcionais:
#   QSI_TESTES_DIR   pasta de resultados partilhada (correr_todos.sh)
#   QSI_SESSAO       diretório da sessão CORE (omissão: /tmp/pycore.* mais recente)
# =============================================================================

# ------------------------------- Parâmetros ---------------------------------
SERVER_IP="10.0.2.10"
NO_SERVIDOR="Servidor"; NO_VOIP="PC-VoIP"; NO_VIDEO="PC-Video"; NO_BULK="PC-Bulk"
NO_INTRUSO="PC-Intruso"; NO_FW="R1-Firewall"; NO_CLS="R2-Classifier"
NO_POL="R3-Policer"; NO_GARGALO="R4-Monitor"; IF_GARGALO="eth1"
NOS_TODOS=("$NO_VOIP" "$NO_VIDEO" "$NO_BULK" "$NO_INTRUSO" "$NO_FW" "$NO_CLS" "$NO_POL" "$NO_GARGALO" "$NO_SERVIDOR")
# ----------------------------------------------------------------------------

TESTES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TESTES_DIR/.." && pwd)"
UTIL_PY="$TESTES_DIR/util.py"
BOTTLENECK="$REPO_ROOT/scripts/bottleneck.sh"
CHECK_CONN="$REPO_ROOT/scripts/check_connectivity.sh"
BASELINE="$REPO_ROOT/scripts/baseline.sh"
RUN="$REPO_ROOT/traffic/run.sh"
SERVIDOR_SH="$REPO_ROOT/traffic/servidor.sh"
RTT_PROBE="$REPO_ROOT/traffic/rtt_probe.py"
ANALISAR="$REPO_ROOT/analysis/analisar.py"

TID=""; RES_DIR=""; T_DIR=""; LOG=""; TEE_PID=""; SESS=""
N_FALHAS=0; PRIMEIRA_FALHA=""; TERMINADO=0
LIMPEZA=()

ok()    { printf '[OK]    %s\n' "$*"; }
info()  { printf '[INFO]  %s\n' "$*"; }
aviso() { printf '[AVISO] %s\n' "$*"; }
falha() {
  printf '[FALHA] %s\n' "$*"
  N_FALHAS=$((N_FALHAS + 1))
  [ -n "$PRIMEIRA_FALHA" ] || PRIMEIRA_FALHA="$*"
}
# verificar "descrição" comando...  -> [OK] ou [FALHA] conforme o código do comando
verificar() { local d="$1"; shift; if "$@"; then ok "$d"; else falha "$d"; fi; }
secao() { echo; echo "--- $* ($(date '+%H:%M:%S'))"; }

# Comparações numéricas (aceitam decimais; valor vazio ou não numérico -> falso)
_num() { [[ "$1" =~ ^-?[0-9]+([.][0-9]+)?([eE][-+]?[0-9]+)?$ ]]; }
entre()       { _num "$1" && awk -v v="$1" -v a="$2" -v b="$3" 'BEGIN{exit !(v>=a && v<=b)}'; }
menor_igual() { _num "$1" && awk -v v="$1" -v b="$2" 'BEGIN{exit !(v<=b)}'; }
maior_igual() { _num "$1" && awk -v v="$1" -v a="$2" 'BEGIN{exit !(v>=a)}'; }
# verificar_num "descrição" valor op limite [limite2]   (op: entre | <= | >=)
verificar_num() {
  local d="$1" v="$2" op="$3" a="$4" b="${5:-}" r=1
  case "$op" in
    entre) entre "$v" "$a" "$b" && r=0; d="$d = ${v:-?} (aceite: $a a $b)" ;;
    "<=")  menor_igual "$v" "$a" && r=0; d="$d = ${v:-?} (aceite: <= $a)" ;;
    ">=")  maior_igual "$v" "$a" && r=0; d="$d = ${v:-?} (aceite: >= $a)" ;;
  esac
  if [ "$r" -eq 0 ]; then ok "$d"; else falha "$d"; fi
}

# Executa um comando num nó do CORE
# LC_ALL=C: no locale pt_PT o ping rejeita "-i 0.2" (espera vírgula) e traduz o output
no() { local n="$1"; shift; vcmd -c "$SESS/$n" -- env LC_ALL=C "$@"; }

ao_sair() { LIMPEZA+=("$1"); }
_limpar() {
  local c
  [ "${#LIMPEZA[@]}" -gt 0 ] || return 0
  echo; echo "--- Limpeza"
  for c in "${LIMPEZA[@]}"; do
    echo "  $c"
    eval "$c" </dev/null >/dev/null 2>&1 || echo "  (falhou, ignorado)"
  done
  LIMPEZA=()
}

_fix_owner() {
  if [ -n "${SUDO_USER:-}" ]; then
    local grp; grp="$(id -gn "$SUDO_USER" 2>/dev/null || echo "$SUDO_USER")"
    # na pasta partilhada (vboxsf) o chown não tem efeito: ignorar erros
    chown -R "$SUDO_USER:$grp" "$RES_DIR" 2>/dev/null || true
    chown "$SUDO_USER:$grp" "$REPO_ROOT/experiments/testes" "$REPO_ROOT/experiments" 2>/dev/null || true
  fi
}

# Linha final, ficheiro .resultado (lido pelo correr_todos.sh) e saída
_fechar() {
  local linha="$1" rc="$2"
  TERMINADO=1
  set +e
  _limpar
  echo
  echo "$linha"
  echo "Output: $LOG"
  printf '%s\n' "$linha" >"$RES_DIR/.$TID.resultado" 2>/dev/null
  if [ -n "$TEE_PID" ]; then
    exec 1>&3 2>&4 3>&- 4>&-
    wait "$TEE_PID" 2>/dev/null
  fi
  _fix_owner
  exit "$rc"
}

terminar() {
  if [ "$N_FALHAS" -eq 0 ]; then
    _fechar "RESULTADO $TID: PASSOU" 0
  else
    _fechar "RESULTADO $TID: FALHOU ($N_FALHAS verificação(ões); 1.ª: $PRIMEIRA_FALHA)" 1
  fi
}

erro_ambiente() { echo "[ERRO]  $*"; _fechar "RESULTADO $TID: ERRO DE AMBIENTE ($*)" 2; }

_ao_terminar() {
  local rc=$?
  [ "$TERMINADO" -eq 1 ] && return
  _fechar "RESULTADO $TID: FALHOU (abortado inesperadamente, código $rc; ver o output acima)" 1
}

# iniciar_teste ID "descrição" [nós necessários...]
iniciar_teste() {
  TID="$1"; local desc="$2"; shift 2
  local stamp; stamp="$(date +%Y%m%d_%H%M%S)"
  RES_DIR="${QSI_TESTES_DIR:-$REPO_ROOT/experiments/testes/$stamp}"
  if ! mkdir -p "$RES_DIR" 2>/dev/null; then
    echo "Não foi possível criar $RES_DIR (correr com sudo?)" >&2
    echo "RESULTADO $TID: ERRO DE AMBIENTE (sem escrita em $RES_DIR)"; exit 2
  fi
  RES_DIR="$(cd "$RES_DIR" && pwd)"
  T_DIR="$RES_DIR/$TID"
  rm -rf "$T_DIR"; mkdir -p "$T_DIR"
  LOG="$RES_DIR/$TID.txt"
  exec 3>&1 4>&2
  exec > >(tee "$LOG") 2>&1
  TEE_PID=$!
  trap _ao_terminar EXIT
  trap 'echo; echo "Interrompido."; exit 130' INT TERM

  echo "===== $TID — $desc ====="
  echo "Data:        $(date '+%Y-%m-%d %H:%M:%S')"
  echo "Repositório: $REPO_ROOT (commit $(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo '?'))"
  echo "Resultados:  $T_DIR"

  command -v python3 >/dev/null 2>&1 || erro_ambiente "python3 não encontrado na VM"
  [ "${PRECISA_SESSAO:-1}" -eq 1 ] && garantir_sessao "$@"
  return 0
}

# Root, vcmd, sessão CORE ativa e os nós indicados; erro de ambiente se faltar
garantir_sessao() {
  [ "$EUID" -eq 0 ] || erro_ambiente "é preciso root: sudo bash $0"
  command -v vcmd >/dev/null 2>&1 || erro_ambiente "vcmd não encontrado (correr na VM do CORE, fora dos nós)"
  SESS="${QSI_SESSAO:-}"
  if [ -z "$SESS" ]; then
    SESS=$(ls -d /tmp/pycore.* 2>/dev/null | sort -t. -k2 -n | tail -1 || true)
  fi
  { [ -n "$SESS" ] && [ -d "$SESS" ]; } || erro_ambiente "nenhuma sessão CORE ativa (carregar em Start; ou QSI_SESSAO=/tmp/pycore.N)"
  echo "Sessão:      $SESS"
  local n
  for n in "$@"; do
    [ -S "$SESS/$n" ] || erro_ambiente "nó $n não existe na sessão $SESS"
  done
}

# Garante o tbf do gargalo (idempotente). Erro de ambiente se falhar.
garantir_tbf() {
  if bash "$BOTTLENECK" --sessao "$SESS" </dev/null >"$T_DIR/tbf_aplicar.txt" 2>&1; then
    info "tbf do gargalo aplicado (scripts/bottleneck.sh)"
  else
    sed 's/^/  /' "$T_DIR/tbf_aplicar.txt"
    erro_ambiente "bottleneck.sh falhou (ver $T_DIR/tbf_aplicar.txt)"
  fi
}

# Garante os servidores iperf3 e o eco das sondas. Erro de ambiente se falhar.
garantir_servidor() {
  if no "$NO_SERVIDOR" bash "$SERVIDOR_SH" </dev/null >"$T_DIR/servidor.txt" 2>&1; then
    info "servidores iperf3 e eco das sondas à escuta (traffic/servidor.sh)"
  else
    sed 's/^/  /' "$T_DIR/servidor.txt"
    erro_ambiente "servidor.sh falhou no nó Servidor (ver $T_DIR/servidor.txt)"
  fi
}

# Garante que o PC-VoIP chega ao Servidor (OSPF convergido)
garantir_conectividade() {
  if no "$NO_VOIP" ping -c 2 -W 2 "$SERVER_IP" </dev/null >/dev/null 2>&1; then
    info "PC-VoIP chega ao Servidor"
  else
    erro_ambiente "PC-VoIP não chega ao Servidor (o OSPF já convergiu? esperar ~40 s depois do Start)"
  fi
}

# Métricas de ficheiros (via util.py). Uso: eval "$(metricas iperf FICH)"
metricas() { python3 "$UTIL_PY" "$@"; }

# Procura um padrão nos ficheiros indicados (sem erro se não existirem)
contem() { local p="$1"; shift; grep -Eqs -- "$p" "$@"; }
