#!/usr/bin/env bash
# =============================================================================
# T03_servidor.sh — traffic/servidor.sh: arranque, idempotência, --estado, --parar (passos 5 e 5a)
#
# O que testa, no nó Servidor (via vcmd):
#   1) arranque: código 0, 6 linhas [OK] (5201-5203/tcp do iperf3 e
#      5211-5213/udp do eco das sondas) e as portas à escuta segundo o `ss`;
#   2) idempotência: correr outra vez -> continua tudo à escuta, sem processos
#      duplicados (3 iperf3 servidores e 1 eco);
#   3) --estado: código 0 com tudo à escuta;
#   4) --parar: sem processos e sem portas à escuta; --estado passa a código 1;
#   5) arranque de novo (deixa o Servidor pronto para os testes seguintes).
# Pré-condições: sessão CORE em Start.
# Duração: ~15 s.
# Como se executa (VM, fora dos nós):
#   sudo bash /home/core/qsi/testes/T03_servidor.sh
# Saída: experiments/testes/<data>/T03.txt e T03/*.txt.
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ------------------------- Critérios de aceitação ---------------------------
PORTAS_TCP=(5201 5202 5203)        # iperf3 (controlo TCP; dados UDP/TCP na mesma porta)
PORTAS_UDP=(5211 5212 5213)        # eco das sondas de RTT
OK_ESPERADOS=6                     # linhas [OK] do servidor.sh
IPERF_ESPERADOS=3                  # processos "iperf3 -s"
ECO_ESPERADOS=1                    # processos "rtt_probe.py servidor"
# ----------------------------------------------------------------------------

iniciar_teste T03 "servidor.sh: arranque, idempotência, --estado, --parar" "$NO_SERVIDOR"

# Deixa sempre o Servidor a correr no fim (estado normal depois do run.sh)
ao_sair "vcmd -c '$SESS/$NO_SERVIDOR' -- bash '$SERVIDOR_SH'"

# Contagem de processos. Os padrões não se apanham a si próprios na linha de
# comando do vcmd (pgrep -x compara só o nome; [.] não casa com o texto "[.]").
n_iperf() { no "$NO_SERVIDOR" pgrep -c -x iperf3 </dev/null 2>/dev/null || true; }
n_eco()   { no "$NO_SERVIDOR" pgrep -fc 'rtt_probe[.]py servidor' </dev/null 2>/dev/null || true; }
escuta_tcp() { no "$NO_SERVIDOR" ss -ltn "sport = :$1" </dev/null 2>/dev/null | tail -n +2 | grep -q .; }
escuta_udp() { no "$NO_SERVIDOR" ss -lun "sport = :$1" </dev/null 2>/dev/null | tail -n +2 | grep -q .; }

verificar_portas() {   # $1 = "sim" (à escuta) ou "nao"
  local p
  for p in "${PORTAS_TCP[@]}"; do
    if [ "$1" = sim ]; then verificar "$p/tcp à escuta (ss)" escuta_tcp "$p"
    else verificar "$p/tcp livre (ss)" bash -c "! vcmd -c '$SESS/$NO_SERVIDOR' -- ss -ltn 'sport = :$p' | tail -n +2 | grep -q ."; fi
  done
  for p in "${PORTAS_UDP[@]}"; do
    if [ "$1" = sim ]; then verificar "$p/udp à escuta (ss)" escuta_udp "$p"
    else verificar "$p/udp livre (ss)" bash -c "! vcmd -c '$SESS/$NO_SERVIDOR' -- ss -lun 'sport = :$p' | tail -n +2 | grep -q ."; fi
  done
}

arrancar() {   # $1 = nome do ficheiro de saída
  local rc=0
  no "$NO_SERVIDOR" bash "$SERVIDOR_SH" </dev/null >"$T_DIR/$1" 2>&1 || rc=$?
  sed 's/^/  /' "$T_DIR/$1"
  verificar "servidor.sh com código 0 (foi $rc)" test "$rc" -eq 0
  verificar_num "linhas [OK] do servidor.sh" "$(grep -c '^\[OK\]' "$T_DIR/$1" || true)" entre "$OK_ESPERADOS" "$OK_ESPERADOS"
}

secao "1) Arranque"
arrancar arranque1.txt
verificar_portas sim

secao "2) Idempotência (2.º arranque seguido)"
arrancar arranque2.txt
verificar_portas sim
verificar_num "processos iperf3 -s" "$(n_iperf)" entre "$IPERF_ESPERADOS" "$IPERF_ESPERADOS"
verificar_num "processos do eco (rtt_probe.py servidor)" "$(n_eco)" entre "$ECO_ESPERADOS" "$ECO_ESPERADOS"

secao "3) --estado"
rc=0; no "$NO_SERVIDOR" bash "$SERVIDOR_SH" --estado </dev/null >"$T_DIR/estado1.txt" 2>&1 || rc=$?
sed 's/^/  /' "$T_DIR/estado1.txt"
verificar "--estado com código 0 com tudo à escuta (foi $rc)" test "$rc" -eq 0

secao "4) --parar"
rc=0; no "$NO_SERVIDOR" bash "$SERVIDOR_SH" --parar </dev/null >"$T_DIR/parar.txt" 2>&1 || rc=$?
sed 's/^/  /' "$T_DIR/parar.txt"
verificar "--parar com código 0 (foi $rc)" test "$rc" -eq 0
sleep 1
verificar_num "processos iperf3 -s depois de --parar" "$(n_iperf)" entre 0 0
verificar_num "processos do eco depois de --parar" "$(n_eco)" entre 0 0
verificar_portas nao
rc=0; no "$NO_SERVIDOR" bash "$SERVIDOR_SH" --estado </dev/null >"$T_DIR/estado2.txt" 2>&1 || rc=$?
verificar "--estado com código 1 depois de --parar (foi $rc)" test "$rc" -eq 1

secao "5) Arranque de novo"
arrancar arranque3.txt
verificar_portas sim

terminar
