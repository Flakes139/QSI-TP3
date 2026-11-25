#!/usr/bin/env python3
# =============================================================================
# baseline_resumo.py — Resumo agregado das repetições de uma experiência (passo 6)
#
# Corre na VM (fora dos nós) ou em qualquer máquina com Python 3.7+ (só
# biblioteca padrão). É chamado no fim por `scripts/baseline.sh`, mas pode
# correr-se de novo sobre uma pasta já gravada:
#     python3 /home/core/qsi/scripts/baseline_resumo.py /home/core/qsi/experiments/baseline/<AAAAMMDD_HHMMSS>
#
# Lê as subpastas r1, r2, ... (uma por repetição, gravadas por
# `traffic/run.sh --saida`): voip.json, video.json, bulk.json (iperf3 -J) e
# rtt_ef.json, rtt_af41.json, rtt_be.json (sondas de RTT, passo 5a), e os
# contadores do tbf do gargalo (tbf_antes.txt e tbf_rK.txt, saída de
# `bottleneck.sh --show`; os descartes de cada repetição são a diferença).
# Para cada classe e métrica mostra média, desvio-padrão amostral (n-1) e os
# valores de cada repetição, e compara com os limites da proposta (parâmetros
# no topo). Grava o mesmo texto em <pasta>/resumo.txt e os números em
# <pasta>/agregado.json. A análise completa (CSV, gráficos) é o passo 8.
#
# Código de saída: 0 se encontrou pelo menos uma repetição, 2 caso contrário.
# =============================================================================

import json
import os
import re
import statistics
import sys

# ------------------------------- Parâmetros ---------------------------------
# Limites da proposta (docs/proposta.typ, tabela das classes)
LIM_VOIP_JITTER_MS = 30.0
LIM_VOIP_PERDA_PCT = 1.0
LIM_VOIP_LATENCIA_MS = 150.0      # latência de ida (G.114); comparado com o RTT p95 da sonda EF
LIM_VIDEO_PERDA_PCT = 1.0
CLASSES_IPERF = ["voip", "video", "bulk"]
SONDAS = ["ef", "af41", "be"]
# ----------------------------------------------------------------------------


def ler_json(caminho):
    try:
        with open(caminho, encoding="utf-8") as fh:
            return json.load(fh), None
    except Exception as e:  # ficheiro em falta ou inválido
        return None, str(e)


def campo(end, chave, fontes):
    """Primeiro valor de `chave` nas secções `fontes` do end do iperf3."""
    for f in fontes:
        v = end.get(f, {}).get(chave)
        if v is not None:
            return v
    return None


def metricas_iperf(c, d):
    end = d.get("end", {})
    if c == "bulk":
        rx = end.get("sum_received", {}).get("bits_per_second")
        return {
            "debito_mbps": None if rx is None else rx / 1e6,
            "retransmissoes": end.get("sum_sent", {}).get("retransmits"),
        }
    # UDP: o débito recebido e as perdas vêm de sum_received (iperf3 recentes)
    # ou de sum (iperf3 3.7, o do Ubuntu 20.04), que já traz as estatísticas do servidor
    bps = campo(end, "bits_per_second", ["sum_received", "sum"])
    return {
        "debito_mbps": None if bps is None else bps / 1e6,
        "jitter_ms": campo(end, "jitter_ms", ["sum_received", "sum"]),
        "perda_pct": campo(end, "lost_percent", ["sum_received", "sum"]),
    }


def metricas_sonda(d):
    r = d.get("rtt_ms", {})
    return {
        "rtt_p50_ms": r.get("p50"),
        "rtt_p95_ms": r.get("p95"),
        "jitter_ms": d.get("jitter_ms"),
        "perda_pct": d.get("perda_pct"),
    }


def tbf_descartes(caminho):
    """(enviados_pkt, descartados) cumulativos da qdisc tbf, ou None."""
    try:
        with open(caminho, encoding="utf-8", errors="replace") as fh:
            txt = fh.read()
    except OSError:
        return None
    m = re.search(r"qdisc tbf .*?Sent (\d+) bytes (\d+) pkt \(dropped (\d+)", txt, re.S)
    if not m:
        return None
    return int(m.group(2)), int(m.group(3))


def agregar(valores):
    v = [x for x in valores if isinstance(x, (int, float))]
    if not v:
        return {"n": 0, "media": None, "desvio": None, "valores": valores}
    return {
        "n": len(v),
        "media": statistics.mean(v),
        "desvio": statistics.stdev(v) if len(v) >= 2 else 0.0,
        "valores": valores,
    }


def fmt(x, n=3):
    return "-" if x is None else ("%.*f" % (n, x))


def main(argv):
    if len(argv) != 2:
        print("uso: python3 baseline_resumo.py <pasta da experiência>", file=sys.stderr)
        return 2
    pasta = argv[1]
    reps = sorted((d for d in os.listdir(pasta)
                   if re.fullmatch(r"r\d+", d) and os.path.isdir(os.path.join(pasta, d))),
                  key=lambda d: int(d[1:]))
    if not reps:
        print("Nenhuma repetição (r1, r2, ...) em %s" % pasta, file=sys.stderr)
        return 2

    linhas = []
    out = linhas.append
    erros = []
    dados = {}          # (grupo, métrica) -> lista de valores por repetição

    tbf_ant = tbf_descartes(os.path.join(pasta, "tbf_antes.txt"))

    def junta(grupo, met):
        for k, v in met.items():
            dados.setdefault((grupo, k), []).append(v)

    for r in reps:
        rd = os.path.join(pasta, r)
        for c in CLASSES_IPERF:
            d, e = ler_json(os.path.join(rd, c + ".json"))
            if d is None or "error" in (d or {}):
                erros.append("%s/%s.json: %s" % (r, c, e or d.get("error")))
                d = {}
            junta(c, metricas_iperf(c, d))
        for s in SONDAS:
            d, e = ler_json(os.path.join(rd, "rtt_%s.json" % s))
            if d is None:
                erros.append("%s/rtt_%s.json: %s" % (r, s, e))
                d = {}
            junta("sonda_" + s, metricas_sonda(d))
        # contadores do tbf são cumulativos: descartes da repetição = diferença para a anterior
        # (a base é o tbf_antes.txt, gravado logo depois de o bottleneck.sh zerar os contadores)
        tb = tbf_descartes(os.path.join(pasta, "tbf_%s.txt" % r))
        delta = None
        if tb is not None and tbf_ant is not None:
            delta = tb[1] - tbf_ant[1]
        dados.setdefault(("tbf", "descartes"), []).append(delta)
        tbf_ant = tb

    agg = {"%s.%s" % k: agregar(v) for k, v in dados.items()}

    out("===== Resumo agregado: %s (%d repetição(ões): %s) =====" % (os.path.basename(os.path.abspath(pasta)),
                                                                     len(reps), ", ".join(reps)))
    out("média ± desvio-padrão entre repetições [valor de cada repetição]")
    rotulos = [
        ("voip", "debito_mbps", "VoIP  (UDP, EF*)   débito Mbit/s", 3),
        ("voip", "jitter_ms", "VoIP               jitter ms", 3),
        ("voip", "perda_pct", "VoIP               perda %", 2),
        ("video", "debito_mbps", "Vídeo (UDP, AF41*) débito Mbit/s", 3),
        ("video", "jitter_ms", "Vídeo              jitter ms", 3),
        ("video", "perda_pct", "Vídeo              perda %", 2),
        ("bulk", "debito_mbps", "Bulk  (TCP, BE)    débito Mbit/s", 3),
        ("bulk", "retransmissoes", "Bulk               retransmissões", 0),
    ]
    for s in SONDAS:
        rotulos += [
            ("sonda_" + s, "rtt_p50_ms", "Sonda %-4s         RTT p50 ms" % s.upper(), 3),
            ("sonda_" + s, "rtt_p95_ms", "Sonda %-4s         RTT p95 ms" % s.upper(), 3),
            ("sonda_" + s, "jitter_ms", "Sonda %-4s         jitter ms" % s.upper(), 3),
            ("sonda_" + s, "perda_pct", "Sonda %-4s         perda %%" % s.upper(), 2),
        ]
    rotulos.append(("tbf", "descartes", "tbf R4 eth1        pacotes descartados", 0))
    for g, m, rot, n in rotulos:
        a = agg.get("%s.%s" % (g, m))
        if a is None:
            continue
        vals = " ".join(fmt(v, n) for v in a["valores"])
        out("%-40s %10s ± %-9s [%s]" % (rot, fmt(a["media"], n), fmt(a["desvio"], n), vals))
    out("* sem VNFs o R2 não marca DSCP: todo o tráfego é BE; as etiquetas indicam a classe que representa")

    def media(g, m):
        return agg.get("%s.%s" % (g, m), {}).get("media")

    out("")
    out("Comparação com os limites da proposta (médias):")
    verif = [
        ("VoIP jitter", media("voip", "jitter_ms"), LIM_VOIP_JITTER_MS, "ms"),
        ("VoIP perda", media("voip", "perda_pct"), LIM_VOIP_PERDA_PCT, "%"),
        ("VoIP latência (RTT p95 da sonda EF)", media("sonda_ef", "rtt_p95_ms"), LIM_VOIP_LATENCIA_MS, "ms"),
        ("Vídeo perda", media("video", "perda_pct"), LIM_VIDEO_PERDA_PCT, "%"),
    ]
    limites = {}
    for nome, v, lim, u in verif:
        if v is None:
            estado = "sem dados"
        else:
            estado = "ACIMA do limite" if v > lim else "dentro do limite"
        limites[nome] = {"valor": v, "limite": lim, "estado": estado}
        out("  %-38s %10s %-2s (limite %g %s): %s" % (nome, fmt(v), u, lim, u, estado))

    if erros:
        out("")
        out("Ficheiros em falta ou com erro (%d):" % len(erros))
        for e in erros:
            out("  " + e)

    texto = "\n".join(linhas) + "\n"
    sys.stdout.write(texto)
    with open(os.path.join(pasta, "resumo.txt"), "w", encoding="utf-8", newline="\n") as fh:
        fh.write(texto)
    with open(os.path.join(pasta, "agregado.json"), "w", encoding="utf-8", newline="\n") as fh:
        json.dump({"repeticoes": reps, "metricas": agg, "limites": limites, "erros": erros},
                  fh, indent=2, ensure_ascii=False)
        fh.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
