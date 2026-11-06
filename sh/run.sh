#!/bin/bash
# Corre os 4 scripts de tráfego, cada um no seu nó do CORE, ao mesmo tempo.
# Correr num terminal normal da VM (fora do CORE), com a sessão em Start:
#   sudo ./run_all.sh

DIR="$(cd "$(dirname "$0")" && pwd)"            # pasta onde estão os scripts
SESS=$(ls -d /tmp/pycore.* 2>/dev/null | sort -t. -k2 -n | tail -1)
OUT="$DIR/saida"                                # onde ficam os resultados
mkdir -p "$OUT"

[ "$EUID" -ne 0 ] && { echo "Corre com sudo: sudo ./run_all.sh"; exit 1; }
[ -z "$SESS" ] && { echo "Nenhuma sessão CORE ativa (carrega em Start)"; exit 1; }

no() { vcmd -c "$SESS/$1" -- "${@:2}"; }       # executa um comando num nó

echo "1) Servidor a receber..."
no Servidor bash "$DIR/servidor.sh"
sleep 1

echo "2) Bulk a enviar..."
no PC-Bulk bash "$DIR/bulk.sh" > "$OUT/bulk.txt" 2>&1 &
sleep 3

echo "3) Vídeo, VoIP e ping a enviar..."
no PC-Video bash "$DIR/video.sh" > "$OUT/video.txt" 2>&1 &
no PC-VoIP  bash "$DIR/voip.sh"  > "$OUT/voip.txt"  2>&1 &
no PC-VoIP  ping -c 30 10.0.2.10 > "$OUT/ping.txt"  2>&1 &

echo "   à espera que terminem (~60 s)..."
wait

echo; echo "===== VoIP =====";  tail -4 "$OUT/voip.txt"
echo; echo "===== Vídeo ====="; tail -4 "$OUT/video.txt"
echo; echo "===== Bulk =====";  tail -4 "$OUT/bulk.txt"
echo; echo "===== Ping VoIP ====="; tail -2 "$OUT/ping.txt"
echo; echo "Resultados completos em $OUT"
