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
# Serve também para a experiência com QoS (passo 18, `baseline.sh --com-qos`,
# pasta experiments/qos/<data>/; o meta.txt tem "Modo: qos"). Se existirem,
# lê ainda:
#   tc_r3_antes.txt, tc_r3_rK.txt   `tc -s qdisc/class/filter` da eth1 do R3
#                                   (descartes do police AF41 e de cada classe
#                                   htb por repetição, por diferença)
#   rK/monitor/metricas.csv         séries do exporter do R4 (`run.sh --monitor`):
#                                   bytes por classe DSCP na eth1 do R4
# As funções calcular() e METRICAS são usadas por scripts/comparar_qos.py.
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
LIM_VIDEO_DEBITO_MBPS = 4.75      # "débito ≈ 5 Mbit/s": pelo menos 95 % do nominal
CLASSES_IPERF = ["voip", "video", "bulk"]
SONDAS = ["ef", "af41", "be"]
CLASSES_HTB = [("ef", "1:10"), ("af41", "1:20"), ("be", "1:30")]   # vnfs/policer/policer.sh
MON_OIF = "eth1"                  # interface de saída do R4 para o Servidor (monitor)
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
        "rtt_p99_ms": r.get("p99"),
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


_SENT = r"Sent (\d+) bytes (\d+) pkts? \(dropped (\d+)"


def tc_r3(caminho):
    """Contadores cumulativos do R3: {"police": (pkt, drop), "ef": (bytes, pkt, drop), ...}, ou None."""
    try:
        with open(caminho, encoding="utf-8", errors="replace") as fh:
            txt = fh.read()
    except OSError:
        return None
    r = {}
    i = txt.find(" police ")
    if i >= 0:
        m = re.search(_SENT, txt[i:])
        if m:
            r["police"] = (int(m.group(2)), int(m.group(3)))
    for c, cid in CLASSES_HTB:
        m = re.search(r"^class htb " + re.escape(cid) + r" [^\n]*\n\s*" + _SENT, txt, re.M)
        if m:
            r[c] = (int(m.group(1)), int(m.group(2)), int(m.group(3)))
    return r


def monitor_bytes(caminho):
    """Bytes IP por classe na eth1 do R4 durante a repetição (último − primeiro valor do contador
    qos_class_bytes_total no metricas.csv do coletor) e débito médio no período, ou None."""
    import csv
    pontos = {}
    try:
        with open(caminho, encoding="utf-8", newline="") as fh:
            for row in csv.DictReader(fh):
                if row.get("metrica") != "qos_class_bytes_total":
                    continue
                lab = dict(kv.split("=", 1) for kv in (row.get("labels") or "").split(";") if "=" in kv)
                if lab.get("oif") != MON_OIF:
                    continue
                try:
                    pontos.setdefault(lab.get("class", "").lower(), []).append((float(row["t_s"]),
                                                                                float(row["valor"])))
                except (KeyError, ValueError):
                    continue
    except OSError:
        return None
    if not pontos:
        return None
    r = {}
    for c, pts in pontos.items():
        pts.sort()
        dt = pts[-1][0] - pts[0][0]
        b = pts[-1][1] - pts[0][1]
        r[c] = {"MB": b / 1e6, "mbps": (b * 8 / dt / 1e6) if dt > 0 else None}
    return r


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


def ler_meta(pasta):
    meta = {}
    try:
        with open(os.path.join(pasta, "meta.txt"), encoding="utf-8", errors="replace") as fh:
            for linha in fh:
                m = re.match(r"^([^\s:][^:]*):\s+(.*)$", linha.rstrip("\n"))
                if m:
                    meta.setdefault(m.group(1).strip(), m.group(2).strip())
    except OSError:
        pass
    return meta


def calcular(pasta):
    """Lê a pasta e devolve um dicionário com reps, agg ("grupo.métrica" -> agregado), limites,
    erros, meta, modo ("baseline"/"qos") e texto (o resumo), ou None se não houver repetições."""
    reps = sorted((d for d in os.listdir(pasta)
                   if re.fullmatch(r"r\d+", d) and os.path.isdir(os.path.join(pasta, d))),
                  key=lambda d: int(d[1:]))
    if not reps:
        return None
    meta = ler_meta(pasta)
    modo = "qos" if meta.get("Modo", "").lower().startswith("qos") else "baseline"

    linhas = []
    out = linhas.append
    erros = []
    dados = {}          # (grupo, métrica) -> lista de valores por repetição

    tbf_ant = tbf_descartes(os.path.join(pasta, "tbf_antes.txt"))
    r3_ant = tc_r3(os.path.join(pasta, "tc_r3_antes.txt"))
    tem_r3 = r3_ant is not None
    tem_mon = any(os.path.isfile(os.path.join(pasta, r, "monitor", "metricas.csv")) for r in reps)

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
        if tem_r3:
            # policer e escalonador do R3: mesma lógica de diferenças (contadores zerados ao ativar)
            r3 = tc_r3(os.path.join(pasta, "tc_r3_%s.txt" % r))
            ant = r3_ant or {}
            def dif(chave, i):
                if r3 is None or chave not in r3:
                    return None
                return r3[chave][i] - (ant[chave][i] if chave in ant else 0)
            dados.setdefault(("r3", "police_descartes"), []).append(dif("police", 1))
            for c, _ in CLASSES_HTB:
                dados.setdefault(("r3", c + "_descartes"), []).append(dif(c, 2))
                dados.setdefault(("r3", c + "_pacotes"), []).append(dif(c, 1))
            r3_ant = r3 if r3 is not None else r3_ant
        if tem_mon:
            mon = monitor_bytes(os.path.join(rd, "monitor", "metricas.csv")) or {}
            for c in SONDAS:
                x = mon.get(c) or {}
                dados.setdefault(("monitor", c + "_MB"), []).append(x.get("MB"))
                dados.setdefault(("monitor", c + "_mbps"), []).append(x.get("mbps"))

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
            ("sonda_" + s, "rtt_p99_ms", "Sonda %-4s         RTT p99 ms" % s.upper(), 3),
            ("sonda_" + s, "jitter_ms", "Sonda %-4s         jitter ms" % s.upper(), 3),
            ("sonda_" + s, "perda_pct", "Sonda %-4s         perda %%" % s.upper(), 2),
        ]
    rotulos.append(("tbf", "descartes", "tbf R4 eth1        pacotes descartados", 0))
    rotulos.append(("r3", "police_descartes", "R3 police AF41     pacotes descartados", 0))
    for c, cid in CLASSES_HTB:
        rotulos.append(("r3", c + "_descartes", "R3 htb %-4s %-5s  pacotes descartados" % (cid, c.upper()), 0))
    for c in SONDAS:
        rotulos.append(("monitor", c + "_MB", "Monitor R4 %-4s    MB na eth1" % c.upper(), 2))
        rotulos.append(("monitor", c + "_mbps", "Monitor R4 %-4s    Mbit/s médio" % c.upper(), 3))
    for g, m, rot, n in rotulos:
        a = agg.get("%s.%s" % (g, m))
        if a is None:
            continue
        vals = " ".join(fmt(v, n) for v in a["valores"])
        out("%-40s %10s ± %-9s [%s]" % (rot, fmt(a["media"], n), fmt(a["desvio"], n), vals))
    if modo == "qos":
        out("* com a cadeia de QoS: o R2 marca EF/AF41/BE pelo destino; o R3 escalona (htb) e policia o AF41")
    else:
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
        ("Vídeo débito (~5 Mbit/s)", media("video", "debito_mbps"), -LIM_VIDEO_DEBITO_MBPS, "Mbit/s"),
    ]
    limites = {}
    for nome, v, lim, u in verif:
        minimo = lim < 0                  # limite negativo = valor mínimo (o débito)
        lim = abs(lim)
        if v is None:
            estado = "sem dados"
        elif minimo:
            estado = "ABAIXO do mínimo" if v < lim else "dentro do limite"
        else:
            estado = "ACIMA do limite" if v > lim else "dentro do limite"
        limites[nome] = {"valor": v, "limite": lim, "tipo": "min" if minimo else "max", "estado": estado}
        out("  %-38s %10s %-2s (%s %g %s): %s" % (nome, fmt(v), u, "mínimo" if minimo else "limite", lim, u,
                                                   estado))

    if erros:
        out("")
        out("Ficheiros em falta ou com erro (%d):" % len(erros))
        for e in erros:
            out("  " + e)

    return {"pasta": pasta, "reps": reps, "agg": agg, "limites": limites, "erros": erros, "meta": meta,
            "modo": modo, "texto": "\n".join(linhas) + "\n"}


def main(argv):
    if len(argv) != 2:
        print("uso: python3 baseline_resumo.py <pasta da experiência>", file=sys.stderr)
        return 2
    pasta = argv[1]
    if not os.path.isdir(pasta):
        print("Pasta não existe: %s" % pasta, file=sys.stderr)
        return 2
    res = calcular(pasta)
    if res is None:
        print("Nenhuma repetição (r1, r2, ...) em %s" % pasta, file=sys.stderr)
        return 2
    reps, agg, limites, erros, texto = res["reps"], res["agg"], res["limites"], res["erros"], res["texto"]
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
