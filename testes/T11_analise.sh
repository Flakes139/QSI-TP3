#!/usr/bin/env bash
# =============================================================================
# T11_analise.sh — analysis/analisar.py sobre resultados reais (passo 8)
#
# O que testa: corre a análise (CSV + gráficos) sobre pastas gravadas na VM e
#   o modo comparação:
#   - fontes, por esta ordem: T10/baseline e T08/run desta bateria (se o
#     correr_todos.sh já os correu), senão a pasta mais recente de
#     experiments/baseline/ e de experiments/traffic/; se faltar alguma, corre
#     um `traffic/run.sh -t 10` (precisa então da sessão CORE);
#   - cada fonte: código 0, os 6 CSV com linhas de dados, número de linhas da
#     série e do RTT por pacote coerente com a duração, e os 4 PNG (> 10 kB);
#   - comparação das duas fontes (--comparar a=... b=...): código 0, CSV com as
#     duas etiquetas e os 4 PNG.
# Pré-condições: matplotlib no python3 da VM (senão ERRO DE AMBIENTE, código 2,
#   com a instrução: sudo apt install python3-matplotlib). Sessão CORE só se não
#   houver resultados gravados.
# Duração: ~10 s (~30 s se tiver de gerar dados com o run.sh).
# Como se executa (VM, fora dos nós):
#   sudo bash /home/core/qsi/testes/T11_analise.sh
# Saída: experiments/testes/<data>/T11.txt e T11/analise_*/ (CSV e PNG).
# Código de saída: 0 passou, 1 falhou, 2 erro de ambiente.
# =============================================================================
set -euo pipefail
PRECISA_SESSAO=0
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ------------------------- Critérios de aceitação ---------------------------
CSVS=(resumo_classes.csv resumo_sondas.csv series_iperf.csv rtt_pacotes.csv agregado.csv)
PNGS=(debito_tempo.png rtt_tempo.png rtt_cdf.png perda_jitter.png)
PNG_MIN_BYTES=10000
SERIE_MIN_POR_S=0.8          # linhas da série por classe >= 0,8 x duração (intervalos de 1 s)
RTT_MIN_POR_S=15             # linhas de RTT por sonda >= 15 x duração (20 pkt/s, com folga)
DUR_GERAR=10                 # duração do run.sh, se for preciso gerar dados
# ----------------------------------------------------------------------------

iniciar_teste T11 "Análise do passo 8 sobre resultados reais"

secao "Ambiente"
[ -f "$ANALISAR" ] || erro_ambiente "falta $ANALISAR (passo 8)"
if python3 -c "import matplotlib" 2>/dev/null; then
  ok "matplotlib $(python3 -c 'import matplotlib; print(matplotlib.__version__)')"
else
  erro_ambiente "matplotlib não instalado no python3 da VM: sudo apt install python3-matplotlib (ou pip install matplotlib) e repetir"
fi

secao "Fontes"
# pasta com dados: tem voip.json (run.sh) ou r1/voip.json (baseline.sh)
com_dados() { [ -s "$1/voip.json" ] || [ -s "$1/r1/voip.json" ]; }
mais_recente() { ls -d "$1"/*/ 2>/dev/null | sort | while read -r d; do com_dados "$d" && echo "${d%/}"; done | tail -1; }
FONTES=(); NOMES=()
F="$RES_DIR/T10/baseline"; com_dados "$F" || F="$(mais_recente "$REPO_ROOT/experiments/baseline")"
[ -n "$F" ] && { FONTES+=("$F"); NOMES+=(baseline); }
F="$RES_DIR/T08/run"; com_dados "$F" || F="$(mais_recente "$REPO_ROOT/experiments/traffic")"
[ -n "$F" ] && { FONTES+=("$F"); NOMES+=(run); }
if [ "${#FONTES[@]}" -lt 2 ]; then
  info "só ${#FONTES[@]} fonte(s) gravada(s): a gerar dados com run.sh -t $DUR_GERAR"
  garantir_sessao "$NO_SERVIDOR" "$NO_VOIP" "$NO_VIDEO" "$NO_BULK" "$NO_GARGALO"
  garantir_tbf
  rc=0; bash "$RUN" -t "$DUR_GERAR" --sessao "$SESS" --etiqueta teste_T11 --saida "$T_DIR/run" </dev/null || rc=$?
  [ "$rc" -eq 0 ] || falha "run.sh para gerar dados terminou com código $rc"
  FONTES+=("$T_DIR/run"); NOMES+=(gerado)
fi
for i in "${!FONTES[@]}"; do info "fonte ${NOMES[$i]}: ${FONTES[$i]}"; done

# duração de medição de uma pasta do run.sh (linha "Duração: N s" do meta.txt)
duracao() {
  cat "$1/meta.txt" "$1/r1/meta.txt" 2>/dev/null | sed -nE 's/^Dura[^:]*: +([0-9]+) s.*/\1/p' | head -1 || true
}
linhas_csv() {   # ficheiro, coluna, valor -> nº de linhas com coluna == valor (na 1.ª repetição)
  python3 - "$@" <<'PY'
import csv, sys
f, col, val = sys.argv[1:4]
with open(f, encoding="utf-8") as fh:
    rows = [r for r in csv.DictReader(fh) if r[col] == val]
reps = sorted({r["repeticao"] for r in rows})
print(sum(1 for r in rows if reps and r["repeticao"] == reps[0]))
PY
}

verificar_saida() {   # pasta de saída, nome, duração (ou vazio)
  local out="$1" nome="$2" dur="$3" f n
  for f in "${CSVS[@]}"; do
    n=$(( $(wc -l <"$out/$f" 2>/dev/null || echo 1) - 1 ))
    verificar_num "$nome: $f, linhas de dados" "$n" ">=" 1
  done
  for f in "${PNGS[@]}"; do
    n=$(stat -c %s "$out/$f" 2>/dev/null || echo 0)
    verificar_num "$nome: $f, bytes" "$n" ">=" "$PNG_MIN_BYTES"
  done
  if [ -n "$dur" ]; then
    verificar_num "$nome: série do VoIP (linhas na 1.ª repetição)" "$(linhas_csv "$out/series_iperf.csv" classe voip)" \
      ">=" "$(awk -v d="$dur" -v k="$SERIE_MIN_POR_S" 'BEGIN{printf "%d", d*k}')"
    verificar_num "$nome: RTT por pacote da sonda EF (linhas na 1.ª repetição)" "$(linhas_csv "$out/rtt_pacotes.csv" sonda ef)" \
      ">=" "$((dur * RTT_MIN_POR_S))"
  fi
}

for i in "${!FONTES[@]}"; do
  secao "Análise de ${NOMES[$i]}"
  OUT="$T_DIR/analise_${NOMES[$i]}"
  rc=0; python3 "$ANALISAR" "${FONTES[$i]}" -o "$OUT" || rc=$?
  verificar "analisar.py com código 0 (foi $rc)" test "$rc" -eq 0
  verificar_saida "$OUT" "${NOMES[$i]}" "$(duracao "${FONTES[$i]}")"
done

# só uma fonte (não havia nada gravado): compara-a consigo própria
if [ "${#FONTES[@]}" -lt 2 ]; then FONTES+=("${FONTES[0]}"); NOMES+=("${NOMES[0]}_2"); fi

secao "Comparação ${NOMES[0]} vs ${NOMES[1]}"
OUT="$T_DIR/analise_comparacao"
rc=0; python3 "$ANALISAR" --comparar "${NOMES[0]}=${FONTES[0]}" "${NOMES[1]}=${FONTES[1]}" -o "$OUT" || rc=$?
verificar "analisar.py --comparar com código 0 (foi $rc)" test "$rc" -eq 0
verificar_saida "$OUT" "comparação" ""
for e in "${NOMES[0]}" "${NOMES[1]}"; do
  verificar "comparação: etiqueta '$e' no resumo_classes.csv" contem "^$e," "$OUT/resumo_classes.csv"
done

terminar
