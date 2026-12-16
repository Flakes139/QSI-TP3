#!/usr/bin/env python3
# =============================================================================
# comparar_qos.py — Tabela antes/depois (sem QoS vs cadeia completa), passo 18
#
# Corre na VM (fora dos nós, sem sudo) ou em qualquer máquina com Python 3.7+
# (só biblioteca padrão). É chamado no fim por `scripts/experiencia_qos.sh`
# (= `baseline.sh --com-qos`), mas pode correr-se à mão sobre pastas gravadas:
#     python3 /home/core/qsi/scripts/comparar_qos.py \
#         /home/core/qsi/experiments/baseline/<data> /home/core/qsi/experiments/qos/<data>
#     python3 scripts/comparar_qos.py BASE QOS -o /tmp/tabela.md
#
# Lê as duas pastas com scripts/baseline_resumo.py (calcular(): média e desvio
# entre repetições, sem escrever nada nas pastas) e escreve uma tabela em
# Markdown pronta a colar no relatório: por métrica e classe, baseline
# (média ± desvio) vs QoS (média ± desvio), variação, limite da proposta e se
# cada experiência o cumpre. Inclui os descartes do tbf do R4, do police e das
# classes htb do R3 e os bytes por classe do monitor do R4 (quando existem).
# Saída por omissão: <QOS>/comparacao/tabela.md (também mostrada no ecrã).
#
# Código de saída: 0 em sucesso, 2 em erro de utilização ou pasta sem repetições.
# =============================================================================

import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import baseline_resumo as br  # noqa: E402

# ------------------------------- Parâmetros ---------------------------------
# Limites da proposta (docs/proposta.typ, tabela das classes): (tipo, valor)
LIM = {
    ("voip", "jitter_ms"): ("max", br.LIM_VOIP_JITTER_MS),
    ("voip", "perda_pct"): ("max", br.LIM_VOIP_PERDA_PCT),
    ("sonda_ef", "rtt_p95_ms"): ("max", br.LIM_VOIP_LATENCIA_MS),   # latência do VoIP (RTT ≥ ida)
    ("video", "perda_pct"): ("max", br.LIM_VIDEO_PERDA_PCT),
    ("video", "debito_mbps"): ("min", br.LIM_VIDEO_DEBITO_MBPS),
}
# (grupo, métrica, classe, métrica no relatório, unidade, casas decimais)
LINHAS = [
    ("voip", "debito_mbps", "VoIP (EF)", "Débito recebido", "Mbit/s", 3),
    ("voip", "jitter_ms", "VoIP (EF)", "Jitter (iperf3)", "ms", 3),
    ("voip", "perda_pct", "VoIP (EF)", "Perda", "%", 2),
    ("sonda_ef", "rtt_p50_ms", "Sonda EF", "RTT p50", "ms", 2),
    ("sonda_ef", "rtt_p95_ms", "Sonda EF", "RTT p95", "ms", 2),
    ("sonda_ef", "rtt_p99_ms", "Sonda EF", "RTT p99", "ms", 2),
    ("sonda_ef", "jitter_ms", "Sonda EF", "Jitter do RTT", "ms", 3),
    ("sonda_ef", "perda_pct", "Sonda EF", "Perda", "%", 2),
    ("video", "debito_mbps", "Vídeo (AF41)", "Débito recebido", "Mbit/s", 3),
    ("video", "jitter_ms", "Vídeo (AF41)", "Jitter (iperf3)", "ms", 3),
    ("video", "perda_pct", "Vídeo (AF41)", "Perda", "%", 2),
    ("sonda_af41", "rtt_p50_ms", "Sonda AF41", "RTT p50", "ms", 2),
    ("sonda_af41", "rtt_p95_ms", "Sonda AF41", "RTT p95", "ms", 2),
    ("sonda_af41", "rtt_p99_ms", "Sonda AF41", "RTT p99", "ms", 2),
    ("sonda_af41", "perda_pct", "Sonda AF41", "Perda", "%", 2),
    ("bulk", "debito_mbps", "Bulk (BE)", "Débito recebido", "Mbit/s", 3),
    ("bulk", "retransmissoes", "Bulk (BE)", "Retransmissões TCP", "", 0),
    ("sonda_be", "rtt_p50_ms", "Sonda BE", "RTT p50", "ms", 2),
    ("sonda_be", "rtt_p95_ms", "Sonda BE", "RTT p95", "ms", 2),
    ("sonda_be", "rtt_p99_ms", "Sonda BE", "RTT p99", "ms", 2),
    ("sonda_be", "perda_pct", "Sonda BE", "Perda", "%", 2),
]
LINHAS_CONTADORES = [
    ("tbf", "descartes", "R4 tbf (gargalo)", "Pacotes descartados por repetição", "", 0),
    ("r3", "police_descartes", "R3 police AF41", "Pacotes descartados por repetição", "", 0),
    ("r3", "ef_descartes", "R3 htb 1:10 EF", "Pacotes descartados (fila)", "", 0),
    ("r3", "af41_descartes", "R3 htb 1:20 AF41", "Pacotes descartados (fila)", "", 0),
    ("r3", "be_descartes", "R3 htb 1:30 BE", "Pacotes descartados (fila)", "", 0),
    ("r3", "ef_pacotes", "R3 htb 1:10 EF", "Pacotes enviados", "", 0),
    ("r3", "af41_pacotes", "R3 htb 1:20 AF41", "Pacotes enviados", "", 0),
    ("r3", "be_pacotes", "R3 htb 1:30 BE", "Pacotes enviados", "", 0),
    ("monitor", "ef_MB", "Monitor R4 EF", "Bytes IP na eth1 por repetição", "MB", 2),
    ("monitor", "af41_MB", "Monitor R4 AF41", "Bytes IP na eth1 por repetição", "MB", 2),
    ("monitor", "be_MB", "Monitor R4 BE", "Bytes IP na eth1 por repetição", "MB", 2),
    ("monitor", "ef_mbps", "Monitor R4 EF", "Débito médio na eth1", "Mbit/s", 3),
    ("monitor", "af41_mbps", "Monitor R4 AF41", "Débito médio na eth1", "Mbit/s", 3),
    ("monitor", "be_mbps", "Monitor R4 BE", "Débito médio na eth1", "Mbit/s", 3),
]
# ----------------------------------------------------------------------------


def num(v, casas):
    return ("%.*f" % (casas, v)).replace(".", ",")


def media_desvio(a, casas):
    if not a or a.get("media") is None:
        return "—"
    if a.get("n", 0) >= 2:
        return "%s ± %s" % (num(a["media"], casas), num(a["desvio"], casas))
    return num(a["media"], casas)


def variacao(b, q):
    if not b or not q or b.get("media") is None or q.get("media") is None:
        return "—"
    vb, vq = b["media"], q["media"]
    if vb == 0:
        return "—" if vq == 0 else "de 0"
    if vq > 0 and vb / vq >= 10:
        return "÷ %s" % num(vb / vq, 0)        # ex.: RTT da EF 100 ms -> 0,3 ms
    if vb > 0 and vq / vb >= 10:
        return "× %s" % num(vq / vb, 0)
    d = 100.0 * (vq - vb) / abs(vb)
    return "≈ 0 %" if abs(d) < 0.5 else "%+.0f %%" % d


def cumpre(a, lim):
    if lim is None:
        return ""
    if not a or a.get("media") is None:
        return "sem dados"
    tipo, v = lim
    ok = a["media"] <= v if tipo == "max" else a["media"] >= v
    return "sim" if ok else "**não**"


def texto_limite(lim, unidade):
    if lim is None:
        return ""
    tipo, v = lim
    return "%s %s %s" % ("≤" if tipo == "max" else "≥", num(v, 2).rstrip("0").rstrip(","), unidade)


def descricao(res):
    m = res["meta"]
    partes = ["%d repetição(ões)" % len(res["reps"])]
    if m.get("Duração"):
        partes.append(m["Duração"].split(" (")[0])
    if m.get("Cenário"):
        partes.append("cenário " + m["Cenário"])
    return ", ".join(partes)


def tabela(base, qos, et_base="Baseline (sem QoS)", et_qos="Com QoS (cadeia R1→R4)"):
    L = []
    o = L.append
    o("# Comparação antes/depois: sem QoS vs cadeia completa (passo 18)")
    o("")
    o("- **%s:** `%s` (%s)" % (et_base, os.path.abspath(base["pasta"]), descricao(base)))
    o("- **%s:** `%s` (%s)" % (et_qos, os.path.abspath(qos["pasta"]), descricao(qos)))
    o("- Valores: média ± desvio-padrão amostral entre repetições. Variação: diferença relativa da QoS em relação "
      "à baseline, ou fator (÷/×) quando muda mais de 10 vezes.")
    o("- Limites da proposta: VoIP latência ≤ 150 ms (comparada com o RTT p95 da sonda EF, que é ida e volta, "
      "por isso conservador), jitter ≤ 30 ms, perda ≤ 1 %; vídeo débito ≈ 5 Mbit/s (≥ 4,75) e perda ≤ 1 %.")
    o("- As sondas de RTT (UDP, 20 pkt/s, 64 B) usam as portas classificadas como EF/AF41/BE; sem QoS são todas BE.")
    o("")
    o("## Métricas por classe")
    o("")
    o("| Classe | Métrica | Unid. | Baseline | QoS | Variação | Limite | Cumpre (base) | Cumpre (QoS) |")
    o("|---|---|---|---|---|---|---|---|---|")
    for g, m, cl, nome, u, c in LINHAS:
        k = "%s.%s" % (g, m)
        b, q = base["agg"].get(k), qos["agg"].get(k)
        if b is None and q is None:
            continue
        lim = LIM.get((g, m))
        o("| %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
            cl, nome, u, media_desvio(b, c), media_desvio(q, c), variacao(b, q), texto_limite(lim, u),
            cumpre(b, lim), cumpre(q, lim)))
    o("")
    o("## Contadores das VNFs e do gargalo (por repetição)")
    o("")
    o("| Onde | Contador | Unid. | Baseline | QoS |")
    o("|---|---|---|---|---|")
    for g, m, onde, nome, u, c in LINHAS_CONTADORES:
        k = "%s.%s" % (g, m)
        b, q = base["agg"].get(k), qos["agg"].get(k)
        if (b is None or b.get("media") is None) and (q is None or q.get("media") is None):
            continue
        o("| %s | %s | %s | %s | %s |" % (onde, nome, u, media_desvio(b, c), media_desvio(q, c)))
    o("")
    o("Baseline: sem VNFs, por isso sem contadores do R3; o monitor do R4 só aparece se estava ativo. "
      "Os bytes do monitor são bytes IP (sem Ethernet) contados antes do tbf, durante toda a repetição "
      "(o bulk começa 5 s antes e acaba 2 s depois das outras classes).")
    erros = [("baseline", e) for e in base["erros"]] + [("qos", e) for e in qos["erros"]]
    if erros:
        o("")
        o("Ficheiros em falta ou com erro: " + "; ".join("%s: %s" % x for x in erros))
    return "\n".join(L) + "\n"


def main(argv=None):
    ap = argparse.ArgumentParser(description="Tabela antes/depois (baseline vs QoS) em Markdown (passo 18).")
    ap.add_argument("baseline", help="pasta da baseline (experiments/baseline/<data>)")
    ap.add_argument("qos", help="pasta da experiência com QoS (experiments/qos/<data>)")
    ap.add_argument("-o", "--saida", help="ficheiro de saída (omissão: <qos>/comparacao/tabela.md)")
    a = ap.parse_args(argv)
    res = []
    for p in (a.baseline, a.qos):
        if not os.path.isdir(p):
            print("Pasta não existe: %s" % p, file=sys.stderr)
            return 2
        r = br.calcular(p)
        if r is None:
            print("Nenhuma repetição (r1, r2, ...) em %s" % p, file=sys.stderr)
            return 2
        res.append(r)
    txt = tabela(*res)
    saida = a.saida or os.path.join(a.qos, "comparacao", "tabela.md")
    os.makedirs(os.path.dirname(os.path.abspath(saida)), exist_ok=True)
    with open(saida, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(txt)
    try:
        sys.stdout.write(txt)
    except UnicodeEncodeError:            # consola do Windows sem UTF-8
        sys.stdout.write(txt.encode("ascii", "replace").decode("ascii"))
    print("\nTabela gravada em %s" % os.path.abspath(saida))
    return 0


if __name__ == "__main__":
    sys.exit(main())
