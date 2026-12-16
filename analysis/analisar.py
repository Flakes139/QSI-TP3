#!/usr/bin/env python3
# =============================================================================
# analisar.py — Análise dos resultados: JSON do iperf3 e sondas de RTT -> CSV + gráficos (passo 8)
#
# Corre FORA do CORE, sobre ficheiros já gravados: na VM (num terminal normal,
# sem sudo) ou no Windows/Linux de qualquer elemento do grupo, com Python 3.7+.
# Só usa a biblioteca padrão e o matplotlib (gráficos). Sem matplotlib gera só
# os CSV e avisa. Instalar o matplotlib:
#     VM (Ubuntu/Debian):  sudo apt install python3-matplotlib
#     Windows / outros:    pip install matplotlib
#
# Entradas (pastas gravadas pelos scripts do projeto):
#   - pasta do traffic/run.sh (experiments/traffic/<data>/ ou a --saida):
#     voip.json, video.json, bulk.json (iperf3 -J), rtt_<classe>.csv/.json
#     (sondas, passo 5a), meta.txt -> uma repetição ("r1");
#   - pasta do scripts/baseline.sh (experiments/baseline/<data>/): subpastas
#     r1, r2, ... (uma por repetição, cada uma como a anterior), tbf_antes.txt
#     e tbf_rK.txt (contadores do tbf: descartes por repetição), meta.txt.
#
# Como se executa (caminhos absolutos ou relativos, tanto faz):
#     python3 /home/core/qsi/analysis/analisar.py /home/core/qsi/experiments/baseline/<data>
#     python3 analysis/analisar.py experiments/traffic/<data> -o /tmp/analise
#     python3 analysis/analisar.py experiments/baseline/<data> --sem-graficos
#     python3 analysis/analisar.py --comparar baseline=experiments/baseline/<X> cadeia=experiments/<...>/<Y>
# Várias pastas sem --comparar: cada uma é analisada à parte.
#
# Saída: <pasta>/analise/ por omissão (com --comparar:
# experiments/comparacoes/<AAAAMMDD_HHMMSS>_<et1>_vs_<et2>/), ou a de -o:
#   resumo_classes.csv   por experiência, repetição e classe: débito recebido e
#                        enviado, jitter, perda, pacotes, retransmissões, erro
#   resumo_sondas.csv    por experiência, repetição e sonda: enviados, perda,
#                        RTT min/média/p50/p95/p99/max, jitter
#   series_iperf.csv     série temporal por intervalo de 1 s do iperf3 (lado do
#                        cliente: débito enviado; no TCP também retransmissões,
#                        cwnd e RTT do TCP). t_s = segundos desde o início da
#                        repetição (o primeiro cliente a arrancar, normalmente o bulk)
#   rtt_pacotes.csv      RTT por pacote das sondas (vazio = perdido), no mesmo eixo t_s
#   tbf.csv              pacotes e descartes do tbf do gargalo por repetição (baseline)
#   agregado.csv         média, desvio-padrão amostral, mín. e máx. entre repetições
#   debito_tempo.png     débito por classe ao longo do tempo (média entre repetições)
#   rtt_tempo.png        RTT das 3 sondas ao longo do tempo (mediana por segundo se
#                        houver várias repetições), perdas marcadas em baixo
#   rtt_cdf.png          CDF do RTT por sonda, com o limite de 150 ms
#   perda_jitter.png     barras (média ± desvio) de perda, jitter e RTT p95 por
#                        classe/sonda, com as linhas dos requisitos (VoIP jitter
#                        <= 30 ms, perda <= 1 %, RTT <= 150 ms)
#   debito_classes.png   barras do débito recebido por classe (média ± desvio, valor escrito)
#   rtt_percentis.png    barras do RTT p50/p95/p99 por sonda (média ± desvio), escala log se
#                        os valores variarem muito (ex.: EF ~0,3 ms com QoS vs ~100 ms sem)
#   No modo comparação os gráficos ficam lado a lado (uma coluna por
#   experiência) ou agrupados por experiência; os CSV juntam todas. Com várias
#   repetições: barras = média ± desvio entre repetições, CDF = todos os
#   pacotes de todas as repetições, séries = média/mediana por segundo.
#   A tabela antes/depois para o relatório é do scripts/comparar_qos.py (passo 18).
#
# Notas: o débito da série temporal do UDP é o enviado (o iperf3 cliente só tem
# o recebido no fim); o resumo usa o recebido. O início de cada cliente do
# iperf3 tem resolução de 1 s (start.timestamp.timesecs).
#
# Código de saída: 0 em sucesso, 1 se alguma pasta não tiver dados reconhecidos,
# 2 em erro de utilização.
# =============================================================================

import argparse
import csv
import json
import math
import os
import re
import statistics
import sys
import textwrap
import time

# ------------------------------- Parâmetros ---------------------------------
LIM_JITTER_MS = 30.0        # VoIP: jitter <= 30 ms (proposta)
LIM_PERDA_PCT = 1.0         # VoIP e vídeo: perda <= 1 %
LIM_RTT_MS = 150.0          # VoIP: latência <= 150 ms (G.114), comparada com o RTT da sonda EF
GARGALO_MBPS = 10.0         # capacidade do gargalo (linha de referência)
CLASSES = ["voip", "video", "bulk"]
SONDAS = ["ef", "af41", "be"]
ROTULO = {"voip": "VoIP", "video": "Vídeo", "bulk": "Bulk",
          "ef": "Sonda EF", "af41": "Sonda AF41", "be": "Sonda BE"}
COR = {"voip": "tab:red", "video": "tab:blue", "bulk": "tab:green",
       "ef": "tab:red", "af41": "tab:blue", "be": "tab:green"}
DPI = 120
SAIDA_OMISSAO = "analise"
REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DIR_COMPARACOES = os.path.join(REPO_ROOT, "experiments", "comparacoes")
# ----------------------------------------------------------------------------


# ------------------------------- Leitura ------------------------------------
def ler_json(caminho):
    try:
        with open(caminho, encoding="utf-8") as fh:
            return json.load(fh), None
    except FileNotFoundError:
        return None, "em falta"
    except Exception as e:
        return None, "inválido (%s)" % e


def ler_meta(caminho):
    meta = {}
    try:
        with open(caminho, encoding="utf-8", errors="replace") as fh:
            for linha in fh:
                m = re.match(r"^([^\s:][^:]*):\s+(.*)$", linha.rstrip("\n"))
                if m:
                    meta.setdefault(m.group(1).strip(), m.group(2).strip())
    except OSError:
        pass
    return meta


def tbf_contadores(caminho):
    """(pacotes, descartados) cumulativos da qdisc tbf em `bottleneck.sh --show`, ou None."""
    try:
        with open(caminho, encoding="utf-8", errors="replace") as fh:
            txt = fh.read()
    except OSError:
        return None
    m = re.search(r"qdisc tbf .*?Sent (\d+) bytes (\d+) pkt \(dropped (\d+)", txt, re.S)
    return (int(m.group(2)), int(m.group(3))) if m else None


def _num(x):
    return x if isinstance(x, (int, float)) and not isinstance(x, bool) else None


def _campo(end, chave, fontes):
    for f in fontes:
        v = end.get(f, {}).get(chave)
        if v is not None:
            return v
    return None


def percentil(ordenados, p):
    if not ordenados:
        return None
    if len(ordenados) == 1:
        return ordenados[0]
    k = (len(ordenados) - 1) * p / 100.0
    i = int(math.floor(k))
    j = min(i + 1, len(ordenados) - 1)
    return ordenados[i] + (ordenados[j] - ordenados[i]) * (k - i)


def inicio_iperf(d):
    ts = d.get("start", {}).get("timestamp", {}).get("timesecs")
    return float(ts) if _num(ts) is not None else None


def resumo_iperf(classe, d, erro):
    r = {"protocolo": "", "debito_mbps": None, "debito_enviado_mbps": None, "jitter_ms": None,
         "perda_pct": None, "pacotes": None, "perdidos": None, "retransmissoes": None,
         "duracao_s": None, "erro": erro or ""}
    if d is None:
        return r
    if "error" in d:
        r["erro"] = str(d["error"])
    r["protocolo"] = d.get("start", {}).get("test_start", {}).get("protocol", "")
    end = d.get("end", {})
    if r["protocolo"] == "TCP" or classe == "bulk" and "sum_sent" in end and "sum" not in end:
        rx = end.get("sum_received", {}).get("bits_per_second")
        tx = end.get("sum_sent", {}).get("bits_per_second")
        r["retransmissoes"] = end.get("sum_sent", {}).get("retransmits")
        r["duracao_s"] = end.get("sum_sent", {}).get("seconds")
    else:
        # iperf3 recentes: sum_received/sum_sent; iperf3 3.7 (Ubuntu 20.04): sum
        rx = _campo(end, "bits_per_second", ["sum_received", "sum"])
        tx = _campo(end, "bits_per_second", ["sum_sent", "sum"])
        r["jitter_ms"] = _campo(end, "jitter_ms", ["sum_received", "sum"])
        r["perda_pct"] = _campo(end, "lost_percent", ["sum_received", "sum"])
        r["pacotes"] = _campo(end, "packets", ["sum_received", "sum"])
        r["perdidos"] = _campo(end, "lost_packets", ["sum_received", "sum"])
        r["duracao_s"] = _campo(end, "seconds", ["sum_received", "sum"])
    r["debito_mbps"] = None if _num(rx) is None else rx / 1e6
    r["debito_enviado_mbps"] = None if _num(tx) is None else tx / 1e6
    return r


def series_iperf(d, t0):
    linhas = []
    if not d:
        return linhas
    ini = inicio_iperf(d)
    base = (ini - t0) if (ini is not None and t0 is not None) else 0.0
    # intervalos do lado do servidor, se o iperf3 tiver corrido com --get-server-output
    srv = (d.get("server_output_json") or {}).get("intervals", [])
    for i, iv in enumerate(d.get("intervals", [])):
        s = iv.get("sum", {})
        st = (iv.get("streams") or [{}])[0]
        linha = {
            "t_inicio_s": base + float(s.get("start", 0.0)),
            "t_s": base + float(s.get("end", 0.0)),
            "debito_mbps": None if _num(s.get("bits_per_second")) is None else s["bits_per_second"] / 1e6,
            "bytes": s.get("bytes"),
            "pacotes": s.get("packets"),
            "retransmissoes": s.get("retransmits"),
            "cwnd_kB": None if _num(st.get("snd_cwnd")) is None else st["snd_cwnd"] / 1000.0,
            "rtt_tcp_ms": None if _num(st.get("rtt")) is None else st["rtt"] / 1000.0,
            "debito_rx_mbps": None, "jitter_ms": None, "perda_pct": None,
            "omitido": 1 if s.get("omitted") else 0,
        }
        if i < len(srv):
            ss = srv[i].get("sum", {})
            if _num(ss.get("bits_per_second")) is not None:
                linha["debito_rx_mbps"] = ss["bits_per_second"] / 1e6
            linha["jitter_ms"] = ss.get("jitter_ms")
            linha["perda_pct"] = ss.get("lost_percent")
        linhas.append(linha)
    return linhas


def ler_rtt_csv(caminho):
    """Lista de (seq, t_envio_unix, rtt_ms ou None), ou None se não existir."""
    try:
        with open(caminho, encoding="utf-8", newline="") as fh:
            out = []
            for row in csv.DictReader(fh):
                try:
                    seq = int(row["seq"])
                    tu = float(row["t_envio_unix"])
                except (KeyError, ValueError, TypeError):
                    continue
                v = (row.get("rtt_ms") or "").strip()
                out.append((seq, tu, float(v) if v else None))
            return out
    except OSError:
        return None


def resumo_sonda(js, pacotes):
    r = {"enviados": None, "recebidos": None, "perda_pct": None, "rtt_min_ms": None,
         "rtt_media_ms": None, "rtt_p50_ms": None, "rtt_p95_ms": None, "rtt_p99_ms": None,
         "rtt_max_ms": None, "jitter_ms": None, "origem": "", "porta": None}
    if js:
        rt = js.get("rtt_ms", {}) or {}
        r.update(enviados=js.get("enviados"), recebidos=js.get("recebidos"), perda_pct=js.get("perda_pct"),
                 rtt_min_ms=rt.get("min"), rtt_media_ms=rt.get("media"), rtt_p50_ms=rt.get("p50"),
                 rtt_p95_ms=rt.get("p95"), rtt_p99_ms=rt.get("p99"), rtt_max_ms=rt.get("max"),
                 jitter_ms=js.get("jitter_ms"), origem=js.get("origem", ""), porta=js.get("porta"))
    elif pacotes:
        # sem JSON: o mesmo cálculo do rtt_probe.py a partir do CSV
        rx = [p[2] for p in sorted(pacotes) if p[2] is not None]
        o = sorted(rx)
        r.update(enviados=len(pacotes), recebidos=len(rx),
                 perda_pct=100.0 * (len(pacotes) - len(rx)) / len(pacotes),
                 rtt_min_ms=o[0] if o else None, rtt_media_ms=statistics.mean(o) if o else None,
                 rtt_p50_ms=percentil(o, 50), rtt_p95_ms=percentil(o, 95), rtt_p99_ms=percentil(o, 99),
                 rtt_max_ms=o[-1] if o else None,
                 jitter_ms=(sum(abs(b - a) for a, b in zip(rx, rx[1:])) / (len(rx) - 1)) if len(rx) >= 2 else None)
    return r


def tem_dados(pasta):
    return any(os.path.isfile(os.path.join(pasta, f)) for f in
               ["voip.json", "video.json", "bulk.json"] + ["rtt_%s.csv" % s for s in SONDAS] +
               ["rtt_%s.json" % s for s in SONDAS])


def descobrir_repeticoes(pasta):
    subs = sorted((d for d in os.listdir(pasta)
                   if re.fullmatch(r"r\d+", d) and os.path.isdir(os.path.join(pasta, d))),
                  key=lambda d: int(d[1:]))
    reps = [(d, os.path.join(pasta, d)) for d in subs if tem_dados(os.path.join(pasta, d))]
    if reps:
        return reps
    return [("r1", pasta)] if tem_dados(pasta) else []


def carregar_experiencia(etiqueta, pasta):
    exp = {"etiqueta": etiqueta, "pasta": os.path.abspath(pasta), "meta": ler_meta(os.path.join(pasta, "meta.txt")),
           "reps": [], "avisos": []}
    tbf_ant = tbf_contadores(os.path.join(pasta, "tbf_antes.txt"))
    for nome, rd in descobrir_repeticoes(pasta):
        rep = {"rep": nome, "meta": ler_meta(os.path.join(rd, "meta.txt")), "classes": {}, "series": {},
               "sondas": {}, "rtt": {}, "tbf": None}
        jsons = {}
        for c in CLASSES:
            d, e = ler_json(os.path.join(rd, c + ".json"))
            jsons[c] = (d, e)
        pacotes = {s: ler_rtt_csv(os.path.join(rd, "rtt_%s.csv" % s)) for s in SONDAS}
        sjs = {s: ler_json(os.path.join(rd, "rtt_%s.json" % s))[0] for s in SONDAS}
        # t0 da repetição: o primeiro a arrancar (iperf3 ou sonda)
        inicios = [inicio_iperf(d) for d, _ in jsons.values() if d]
        for s in SONDAS:
            if pacotes[s]:
                inicios.append(pacotes[s][0][1])
            elif sjs[s] and _num(sjs[s].get("inicio_unix")) is not None:
                inicios.append(float(sjs[s]["inicio_unix"]))
        inicios = [x for x in inicios if x is not None]
        t0 = min(inicios) if inicios else None
        rep["t0_unix"] = t0
        for c in CLASSES:
            d, e = jsons[c]
            if d is None and e == "em falta":
                continue            # classe não lançada nesta experiência (ex.: run.sh --so)
            rep["classes"][c] = resumo_iperf(c, d, None if d is not None else e)
            rep["series"][c] = series_iperf(d, t0)
        for s in SONDAS:
            if pacotes[s] is None and sjs[s] is None:
                continue
            rep["sondas"][s] = resumo_sonda(sjs[s], pacotes[s])
            rep["rtt"][s] = [(seq, (tu - t0) if t0 is not None else tu, r) for seq, tu, r in (pacotes[s] or [])]
        tb = tbf_contadores(os.path.join(pasta, "tbf_%s.txt" % nome))
        if tb is not None:
            rep["tbf"] = {"pacotes": tb[0] - (tbf_ant[0] if tbf_ant else 0),
                          "descartados": tb[1] - (tbf_ant[1] if tbf_ant else 0),
                          "cumulativo": tbf_ant is None}
            tbf_ant = tb
        exp["reps"].append(rep)
    return exp


# ------------------------------ Agregação -----------------------------------
def agregar(valores):
    v = [x for x in valores if _num(x) is not None]
    if not v:
        return {"n": 0, "media": None, "desvio": None, "minimo": None, "maximo": None}
    return {"n": len(v), "media": statistics.mean(v), "desvio": statistics.stdev(v) if len(v) >= 2 else 0.0,
            "minimo": min(v), "maximo": max(v)}


METRICAS_CLASSE = ["debito_mbps", "debito_enviado_mbps", "jitter_ms", "perda_pct", "retransmissoes"]
METRICAS_SONDA = ["rtt_p50_ms", "rtt_p95_ms", "rtt_p99_ms", "rtt_media_ms", "jitter_ms", "perda_pct"]


def agregado(exp):
    ag = {}
    for c in CLASSES:
        for m in METRICAS_CLASSE:
            vals = [r["classes"][c][m] for r in exp["reps"] if c in r["classes"]]
            if vals:
                ag[(c, m)] = agregar(vals)
    for s in SONDAS:
        for m in METRICAS_SONDA:
            vals = [r["sondas"][s][m] for r in exp["reps"] if s in r["sondas"]]
            if vals:
                ag[(s, m)] = agregar(vals)
    vals = [r["tbf"]["descartados"] for r in exp["reps"] if r["tbf"]]
    if vals:
        ag[("tbf", "descartados")] = agregar(vals)
    return ag


# --------------------------------- CSV --------------------------------------
def fmt(v):
    if v is None:
        return ""
    if isinstance(v, float):
        return "%.6g" % v
    return str(v)


def escrever_csv(caminho, cabecalho, linhas):
    with open(caminho, "w", encoding="utf-8", newline="") as fh:
        w = csv.writer(fh, lineterminator="\n")
        w.writerow(cabecalho)
        for l in linhas:
            w.writerow([fmt(x) for x in l])
    return len(linhas)


def gerar_csv(exps, saida):
    feitos = []
    cab = ["experiencia", "repeticao", "classe", "protocolo", "debito_mbps", "debito_enviado_mbps", "jitter_ms",
           "perda_pct", "pacotes", "perdidos", "retransmissoes", "duracao_s", "erro"]
    L = []
    for e in exps:
        for r in e["reps"]:
            for c in CLASSES:
                if c in r["classes"]:
                    x = r["classes"][c]
                    L.append([e["etiqueta"], r["rep"], c] + [x[k] for k in cab[3:]])
    feitos.append(("resumo_classes.csv", escrever_csv(os.path.join(saida, "resumo_classes.csv"), cab, L)))

    cab = ["experiencia", "repeticao", "sonda", "origem", "porta", "enviados", "recebidos", "perda_pct",
           "rtt_min_ms", "rtt_media_ms", "rtt_p50_ms", "rtt_p95_ms", "rtt_p99_ms", "rtt_max_ms", "jitter_ms"]
    L = []
    for e in exps:
        for r in e["reps"]:
            for s in SONDAS:
                if s in r["sondas"]:
                    x = r["sondas"][s]
                    L.append([e["etiqueta"], r["rep"], s] + [x[k] for k in cab[3:]])
    feitos.append(("resumo_sondas.csv", escrever_csv(os.path.join(saida, "resumo_sondas.csv"), cab, L)))

    chaves = ["t_inicio_s", "t_s", "debito_mbps", "bytes", "pacotes", "retransmissoes", "cwnd_kB", "rtt_tcp_ms",
              "debito_rx_mbps", "jitter_ms", "perda_pct", "omitido"]
    L = []
    for e in exps:
        for r in e["reps"]:
            for c in CLASSES:
                for i, x in enumerate(r["series"].get(c, [])):
                    L.append([e["etiqueta"], r["rep"], c, i] + [x[k] for k in chaves])
    feitos.append(("series_iperf.csv", escrever_csv(os.path.join(saida, "series_iperf.csv"),
                                                    ["experiencia", "repeticao", "classe", "intervalo"] + chaves, L)))

    L = []
    for e in exps:
        for r in e["reps"]:
            for s in SONDAS:
                for seq, t, v in r["rtt"].get(s, []):
                    L.append([e["etiqueta"], r["rep"], s, seq, t, v, 1 if v is None else 0])
    feitos.append(("rtt_pacotes.csv", escrever_csv(os.path.join(saida, "rtt_pacotes.csv"),
                                                   ["experiencia", "repeticao", "sonda", "seq", "t_s", "rtt_ms",
                                                    "perdido"], L)))

    L = [[e["etiqueta"], r["rep"], r["tbf"]["pacotes"], r["tbf"]["descartados"], int(r["tbf"]["cumulativo"])]
         for e in exps for r in e["reps"] if r["tbf"]]
    if L:
        feitos.append(("tbf.csv", escrever_csv(os.path.join(saida, "tbf.csv"),
                                               ["experiencia", "repeticao", "pacotes", "descartados",
                                                "cumulativo_sem_base"], L)))

    L = []
    for e in exps:
        for (g, m), a in sorted(agregado(e).items()):
            L.append([e["etiqueta"], g, m, a["n"], a["media"], a["desvio"], a["minimo"], a["maximo"]])
    feitos.append(("agregado.csv", escrever_csv(os.path.join(saida, "agregado.csv"),
                                                ["experiencia", "grupo", "metrica", "n", "media", "desvio",
                                                 "minimo", "maximo"], L)))
    return feitos


# ------------------------------- Gráficos -----------------------------------
def media_por_segundo(listas):
    """listas: [[(t, v), ...] por repetição] -> [(t, média)] com t arredondado ao segundo."""
    acc = {}
    for lst in listas:
        for t, v in lst:
            if v is not None:
                acc.setdefault(int(round(t)), []).append(v)
    return [(t, statistics.mean(acc[t])) for t in sorted(acc)]


def mediana_por_segundo(listas):
    acc = {}
    for lst in listas:
        for t, v in lst:
            if v is not None:
                acc.setdefault(int(math.floor(t)), []).append(v)
    return [(t + 0.5, statistics.median(acc[t])) for t in sorted(acc)]


def _reps(n):
    return "1 repetição" if n == 1 else "%d repetições" % n


def _grelha(plt, n, largura=6.5, altura=4.6):
    fig, axs = plt.subplots(1, n, figsize=(largura * n, altura), squeeze=False, sharey=True)
    return fig, axs[0]


def _legenda_unica(axs):
    """Entradas de legenda de todos os eixos, sem repetir rótulos (pela ordem em que aparecem)."""
    hs, ls = [], []
    for ax in axs:
        for h, l in zip(*ax.get_legend_handles_labels()):
            if l and not l.startswith("_") and l not in ls:
                hs.append(h)
                ls.append(l)
    return hs, ls


def _cabecalho(fig, titulo, subtitulo=None, handles=None, labels=None):
    """Título, subtítulo e legenda numa faixa própria no topo da figura.

    O espaço da faixa é reservado em polegadas (não depende da altura da figura) e
    os eixos ficam por baixo com tight_layout(rect=...), por isso o título nunca se
    sobrepõe aos títulos dos eixos e a legenda nunca tapa os dados. Funciona com o
    matplotlib 3.1 da VM (sem constrained_layout para o suptitle).
    """
    alt = fig.get_figheight()
    y = 1 - 0.08 / alt
    # fig.text e não fig.suptitle: o tight_layout das versões recentes também reserva espaço para o
    # suptitle (o da 3.1 não), o que deixava uma faixa vazia; assim o resultado é igual nas duas
    fig.text(0.5, y, titulo, ha="center", va="top", fontsize=12)
    y -= 0.28 / alt
    if subtitulo:
        # quebra o subtítulo se não couber na largura (~15 caracteres de 9 pt por polegada)
        linhas = textwrap.wrap(subtitulo, max(20, int(fig.get_figwidth() * 15))) or [""]
        fig.text(0.5, y, "\n".join(linhas), ha="center", va="top", fontsize=9, color="0.35")
        y -= (0.08 + 0.15 * len(linhas)) / alt
    if handles:
        # o maior número de colunas em que a legenda cabe na largura da figura (mede-a desenhada)
        render = fig.canvas.get_renderer()
        for ncol in range(min(len(handles), 7), 0, -1):
            leg = fig.legend(handles, labels, loc="upper center", bbox_to_anchor=(0.5, y), ncol=ncol,
                             fontsize=8, frameon=False, handlelength=2.2, columnspacing=1.4, markerscale=4)
            caixa = leg.get_window_extent(render)
            if caixa.width <= 0.98 * fig.bbox.width or ncol == 1:
                break
            try:
                leg.remove()
            except (NotImplementedError, ValueError):    # matplotlib antigo
                fig.legends.remove(leg)
        y -= caixa.height / fig.dpi / alt + 0.04 / alt
    fig.tight_layout(pad=0.6, rect=(0, 0, 1, y))


def _escala_log_y(ax, todos, base_lim):
    """Eixo y logarítmico se os valores variarem muito (ex.: EF ~1 ms vs. baseline ~100 ms)."""
    pos = [v for v in todos if v is not None and v > 0]
    if pos and max(pos) / min(pos) > 50:
        ax.set_yscale("log")
        ax.set_ylim(min(pos) * 0.7, max(max(pos), base_lim) * 1.5)
        _numeros_simples(ax.yaxis)
        return True
    ax.set_ylim(0, max(max(pos) if pos else 0, base_lim) * 1.08)
    return False


def _linha_limite(ax, y, texto, cor="red"):
    """Linha horizontal de requisito com o texto por cima, à esquerda (em vez de entrada na legenda)."""
    ax.axhline(y, color=cor, ls="--", lw=1.2)
    ax.annotate(texto, xy=(0.01, y), xycoords=("axes fraction", "data"), xytext=(0, 2),
                textcoords="offset points", ha="left", va="bottom", fontsize=8, color=cor)


def graf_debito_tempo(plt, exps, caminho):
    fig, axs = _grelha(plt, len(exps))
    todos = []
    for ax, e in zip(axs, exps):
        nrep = len(e["reps"])
        for c in CLASSES:
            listas = [[(x["t_s"], x["debito_mbps"]) for x in r["series"].get(c, [])] for r in e["reps"]]
            if not any(listas):
                continue
            todos += [p[1] for l in listas for p in l if p[1] is not None]
            if nrep > 1:
                for l in listas:
                    if l:
                        ax.plot([p[0] for p in l], [p[1] for p in l], color=COR[c], alpha=0.25, lw=0.8)
            m = media_por_segundo(listas)
            ax.plot([p[0] for p in m], [p[1] for p in m], color=COR[c], lw=1.8, label=ROTULO[c])
        ax.axhline(GARGALO_MBPS, color="0.4", ls="--", lw=1, label="gargalo %g Mbit/s" % GARGALO_MBPS)
        if len(exps) > 1:
            ax.set_title("%s (%s)" % (e["etiqueta"], _reps(nrep)), fontsize=10)
        ax.set_xlabel("tempo desde o início da repetição (s)")
        ax.grid(alpha=0.3)
    axs[0].set_ylabel("débito enviado por intervalo de 1 s (Mbit/s)")
    axs[0].set_ylim(0, max(todos + [GARGALO_MBPS]) * 1.08)
    varias = any(len(e["reps"]) > 1 for e in exps)
    finas = "linhas finas = cada repetição, grossa = média" if varias else None
    if len(exps) > 1:
        sub = finas
    else:
        sub = "; ".join(x for x in ["%s (%s)" % (exps[0]["etiqueta"], _reps(len(exps[0]["reps"]))), finas] if x)
    _cabecalho(fig, "Débito por classe ao longo do tempo (iperf3, lado do cliente)", sub, *_legenda_unica(axs))
    fig.savefig(caminho, dpi=DPI)
    plt.close(fig)


def graf_rtt_tempo(plt, exps, caminho):
    fig, axs = _grelha(plt, len(exps))
    todos = []
    for ax, e in zip(axs, exps):
        nrep = len(e["reps"])
        for s in SONDAS:
            listas = [[(t, v) for _, t, v in r["rtt"].get(s, [])] for r in e["reps"]]
            if not any(listas):
                continue
            if nrep == 1:
                pts = [p for p in listas[0] if p[1] is not None]
                ax.plot([p[0] for p in pts], [p[1] for p in pts], ".", ms=2, color=COR[s], label=ROTULO[s])
                todos += [p[1] for p in pts]
            else:
                m = mediana_por_segundo(listas)
                ax.plot([p[0] for p in m], [p[1] for p in m], color=COR[s], lw=1.5, label=ROTULO[s])
                todos += [p[1] for p in m]
            perdas = [t for l in listas for t, v in l if v is None]
            if perdas:
                ax.plot(perdas, [0.02] * len(perdas), "|", color=COR[s], ms=8, alpha=0.6,
                        transform=ax.get_xaxis_transform())
        ax.axhline(LIM_RTT_MS, color="0.3", ls="--", lw=1, label="limite %g ms" % LIM_RTT_MS)
        if len(exps) > 1:
            ax.set_title("%s (%s)" % (e["etiqueta"], _reps(nrep)), fontsize=10)
        ax.set_xlabel("tempo desde o início da repetição (s)")
        ax.grid(alpha=0.3, which="both")
    log = _escala_log_y(axs[0], todos, LIM_RTT_MS)        # sharey: vale para todos os eixos
    axs[0].set_ylabel("RTT (ms%s); | em baixo = pacote perdido" % (", escala log" if log else ""))
    modos = {len(e["reps"]) > 1 for e in exps}
    nota = "; ".join(t for v, t in [(True, "várias repetições: linha = mediana por segundo"),
                                    (False, "uma repetição: um ponto por pacote")] if v in modos)
    sub = nota if len(exps) > 1 else "%s (%s); %s" % (exps[0]["etiqueta"], _reps(len(exps[0]["reps"])), nota)
    _cabecalho(fig, "RTT das sondas por classe ao longo do tempo", sub, *_legenda_unica(axs))
    fig.savefig(caminho, dpi=DPI)
    plt.close(fig)


def _cdf(ax, valores, **kw):
    o = sorted(valores)
    if not o:
        return
    ax.plot(o, [(i + 1) / len(o) for i in range(len(o))], **kw)


def _escala_log(ax, todos):
    pos = [v for v in todos if v > 0]
    if pos and max(pos) / min(pos) > 20:
        ax.set_xscale("log")
        _numeros_simples(ax.xaxis)


def _numeros_simples(eixo):
    """Escala log com marcas 1, 10, 100 (em vez de 10^0, 4x10^1, ...)."""
    from matplotlib import ticker
    eixo.set_major_locator(ticker.LogLocator(subs=(1.0, 2.0, 5.0)))
    eixo.set_major_formatter(ticker.FuncFormatter(lambda v, _: "%g" % v))
    eixo.set_minor_formatter(ticker.NullFormatter())


def graf_rtt_cdf(plt, exps, caminho):
    if len(exps) == 1:
        e = exps[0]
        fig, ax = plt.subplots(figsize=(7, 4.9))
        todos = []
        for s in SONDAS:
            v = [x for r in e["reps"] for _, _, x in r["rtt"].get(s, []) if x is not None]
            todos += v
            _cdf(ax, v, color=COR[s], lw=1.6, label="%s (n=%d)" % (ROTULO[s], len(v)))
        axs = [ax]
        sub = "%s (%s)" % (e["etiqueta"], _reps(len(e["reps"])))
    else:
        fig, axs = plt.subplots(1, len(SONDAS), figsize=(5.5 * len(SONDAS), 4.6), squeeze=False, sharey=True)
        axs = axs[0]
        todos = []
        for ax, s in zip(axs, SONDAS):
            for i, e in enumerate(exps):
                v = [x for r in e["reps"] for _, _, x in r["rtt"].get(s, []) if x is not None]
                todos += v
                # n no título do eixo não cabe para várias experiências: vai no rótulo da legenda comum
                _cdf(ax, v, lw=1.6, color="C%d" % i, label=e["etiqueta"])
            ax.set_title(ROTULO[s], fontsize=10)
        sub = "; ".join("%s: %s" % (e["etiqueta"], _reps(len(e["reps"]))) for e in exps)
    for ax in axs:
        ax.axvline(LIM_RTT_MS, color="0.3", ls="--", lw=1, label="limite %g ms" % LIM_RTT_MS)
        _escala_log(ax, todos)
        ax.set_xlabel("RTT (ms)")
        ax.set_ylim(0, 1.03)
        ax.grid(alpha=0.3, which="both")
    axs[0].set_ylabel("fração de pacotes recebidos")
    _cabecalho(fig, "CDF do RTT por sonda" + ("" if len(exps) == 1 else ": comparação"), sub,
               *_legenda_unica(axs))
    fig.savefig(caminho, dpi=DPI)
    plt.close(fig)


def graf_perda_jitter(plt, exps, caminho):
    paineis = [
        ("Perda (%)", "perda_pct", ["voip", "video", "ef", "af41", "be"], LIM_PERDA_PCT, "limite perda %g %%"),
        ("Jitter (ms)", "jitter_ms", ["voip", "video", "ef", "af41", "be"], LIM_JITTER_MS,
         "limite jitter VoIP %g ms"),
        ("RTT p95 (ms)", "rtt_p95_ms", ["ef", "af41", "be"], LIM_RTT_MS, "limite RTT %g ms"),
    ]
    ags = [agregado(e) for e in exps]
    fig, axs = plt.subplots(1, len(paineis), figsize=(5.5 * len(paineis), 4.6), squeeze=False)
    axs = axs[0]
    n = len(exps)
    larg = 0.8 / n
    for ax, (titulo, met, grupos, lim, rot_lim) in zip(axs, paineis):
        grupos = [g for g in grupos if any((g, met) in a for a in ags)]
        topo = lim
        for i, (e, a) in enumerate(zip(exps, ags)):
            xs, ys, es, cores = [], [], [], []
            for j, g in enumerate(grupos):
                v = a.get((g, met))
                if v and v["media"] is not None:
                    xs.append(j + (i - (n - 1) / 2) * larg)
                    ys.append(v["media"])
                    es.append(v["desvio"] or 0.0)
                    # uma experiência: cor da classe; comparação: cor da experiência
                    cores.append(COR[g] if n == 1 else "C%d" % i)
                    topo = max(topo, v["media"] + (v["desvio"] or 0.0))
            if xs:
                ax.bar(xs, ys, width=larg, yerr=es, capsize=3, color=cores, edgecolor="black", lw=0.5,
                       label=e["etiqueta"] if n > 1 else None)
        _linha_limite(ax, lim, rot_lim % lim)
        ax.set_ylim(0, topo * 1.15)
        ax.set_xticks(range(len(grupos)))
        ax.set_xticklabels([ROTULO[g] for g in grupos], rotation=20, ha="right", fontsize=8)
        ax.set_title(titulo, fontsize=10)
        ax.grid(axis="y", alpha=0.3)
    if n == 1:
        sub = "%s (%s); barras de erro = desvio-padrão" % (exps[0]["etiqueta"], _reps(len(exps[0]["reps"])))
        hl = ([], [])
    else:
        sub = "barras de erro = desvio-padrão entre repetições"
        hl = _legenda_unica(axs)
    _cabecalho(fig, "Requisitos de QoS: média ± desvio entre repetições"
               + ("" if n == 1 else " (" + " vs ".join(e["etiqueta"] for e in exps) + ")"), sub, *hl)
    fig.savefig(caminho, dpi=DPI)
    plt.close(fig)


def _barras_agrupadas(ax, exps, ags, grupos, chave, log=False, casas=2):
    """Barras média ± desvio: um grupo por elemento de `grupos` ((rótulo, (grupo, métrica))), uma barra por
    experiência, com o valor escrito por cima. Devolve os valores desenhados (para a escala)."""
    n = len(exps)
    larg = 0.8 / n
    todos = []
    for i, (e, a) in enumerate(zip(exps, ags)):
        xs, ys, es = [], [], []
        for j, (_, k) in enumerate(grupos):
            v = a.get(k)
            if v and v["media"] is not None:
                xs.append(j + (i - (n - 1) / 2) * larg)
                ys.append(v["media"])
                es.append(v["desvio"] or 0.0)
        if not xs:
            continue
        cor = chave(i) if callable(chave) else chave
        ax.bar(xs, ys, width=larg, yerr=es, capsize=3, color=cor, edgecolor="black", lw=0.5,
               label=e["etiqueta"] if n > 1 else None)
        for x, y, d in zip(xs, ys, es):
            topo = y + d
            todos.append(topo if topo > 0 else y)
            txt = ("%.*f" % (casas, y)).replace(".", ",")
            ax.annotate(txt, xy=(x, topo if topo > 0 else y), xytext=(0, 2), textcoords="offset points",
                        ha="center", va="bottom", fontsize=7, rotation=90 if n > 2 else 0)
    ax.set_xticks(range(len(grupos)))
    ax.set_xticklabels([g[0] for g in grupos], fontsize=8)
    ax.grid(axis="y", alpha=0.3, which="both")
    pos = [v for v in todos if v > 0]
    if log and pos and max(pos) / min(pos) > 20:
        ax.set_yscale("log")
        ax.set_ylim(min(pos) * 0.5, max(pos) * 4)
        _numeros_simples(ax.yaxis)
    else:
        ax.set_ylim(0, (max(pos) if pos else 1) * 1.2)
    return todos


def _cor_exp(n_exps, classe):
    """Uma experiência: cor da classe; comparação: cor da experiência (C0, C1, ...)."""
    return (lambda i: COR[classe]) if n_exps == 1 else (lambda i: "C%d" % i)


def graf_debito_classes(plt, exps, caminho):
    """Débito médio recebido por classe (média ± desvio entre repetições), lado a lado por experiência."""
    ags = [agregado(e) for e in exps]
    cls = [c for c in CLASSES if any((c, "debito_mbps") in a for a in ags)]
    fig, axs = plt.subplots(1, len(cls), figsize=(3.6 * len(cls), 4.4), squeeze=False)
    axs = axs[0]
    for ax, c in zip(axs, cls):
        _barras_agrupadas(ax, exps, ags, [(ROTULO[c], (c, "debito_mbps"))], _cor_exp(len(exps), c),
                          casas=3 if c == "voip" else 2)
        ax.set_title(ROTULO[c] + (" (tracejado = nominal 5 Mbit/s)" if c == "video" else ""), fontsize=10)
        if c == "video":
            ax.axhline(5.0, color="0.3", ls="--", lw=1)
            ax.set_ylim(0, max(ax.get_ylim()[1], 6.0))
    axs[0].set_ylabel("débito recebido (Mbit/s)")
    sub = ("iperf3, débito recebido no Servidor (no bulk inclui os 5 s antes e 2 s depois da medição); "
           "barras de erro = desvio entre repetições")
    _cabecalho(fig, "Débito por classe" + ("" if len(exps) == 1 else ": " + " vs ".join(e["etiqueta"] for e in exps)),
               sub, *(_legenda_unica(axs) if len(exps) > 1 else ([], [])))
    fig.savefig(caminho, dpi=DPI)
    plt.close(fig)


def graf_rtt_percentis(plt, exps, caminho):
    """RTT p50/p95/p99 por sonda (média ± desvio entre repetições), escala log se os valores variarem muito."""
    ags = [agregado(e) for e in exps]
    sondas = [s for s in SONDAS if any((s, "rtt_p50_ms") in a for a in ags)]
    fig, axs = plt.subplots(1, len(sondas), figsize=(4.6 * len(sondas), 4.6), squeeze=False, sharey=True)
    axs = axs[0]
    todos = []
    for ax, s in zip(axs, sondas):
        grupos = [("p50", (s, "rtt_p50_ms")), ("p95", (s, "rtt_p95_ms")), ("p99", (s, "rtt_p99_ms"))]
        todos += _barras_agrupadas(ax, exps, ags, grupos, _cor_exp(len(exps), s), casas=2)
        ax.set_title(ROTULO[s], fontsize=10)
    pos = [v for v in todos if v > 0]
    if pos and max(pos) / min(pos) > 20:          # sharey: basta no primeiro eixo
        axs[0].set_yscale("log")
        axs[0].set_ylim(min(pos) * 0.5, max(max(pos), LIM_RTT_MS) * 4)
        _numeros_simples(axs[0].yaxis)
        log = True
    else:
        axs[0].set_ylim(0, max(pos + [LIM_RTT_MS]) * 1.2)
        log = False
    for ax in axs:
        _linha_limite(ax, LIM_RTT_MS, "limite %g ms" % LIM_RTT_MS)
    axs[0].set_ylabel("RTT (ms%s)" % (", escala log" if log else ""))
    sub = "sondas UDP de eco (20 pkt/s); barras de erro = desvio entre repetições"
    _cabecalho(fig, "RTT p50 / p95 / p99 por classe"
               + ("" if len(exps) == 1 else ": " + " vs ".join(e["etiqueta"] for e in exps)),
               sub, *(_legenda_unica(axs) if len(exps) > 1 else ([], [])))
    fig.savefig(caminho, dpi=DPI)
    plt.close(fig)


def gerar_graficos(exps, saida):
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
    except ImportError:
        print("[AVISO] matplotlib não instalado: gerados só os CSV. Instalar: "
              "sudo apt install python3-matplotlib (VM) ou pip install matplotlib", file=sys.stderr)
        return None
    feitos = []
    for nome, f in [("debito_tempo.png", graf_debito_tempo), ("rtt_tempo.png", graf_rtt_tempo),
                    ("rtt_cdf.png", graf_rtt_cdf), ("perda_jitter.png", graf_perda_jitter),
                    ("debito_classes.png", graf_debito_classes), ("rtt_percentis.png", graf_rtt_percentis)]:
        try:
            f(plt, exps, os.path.join(saida, nome))
            feitos.append(nome)
        except Exception as ex:          # um gráfico falhado não impede os outros
            print("[AVISO] %s não foi gerado: %s" % (nome, ex), file=sys.stderr)
            plt.close("all")
    return feitos


# --------------------------------- Texto ------------------------------------
def texto_resumo(exps):
    L = []
    for e in exps:
        a = agregado(e)
        L.append("== %s: %s (%d repetição(ões))" % (e["etiqueta"], e["pasta"], len(e["reps"])))
        for g, rot in [("voip", "VoIP "), ("video", "Vídeo"), ("bulk", "Bulk ")]:
            if (g, "debito_mbps") not in a:
                continue
            d = a[(g, "debito_mbps")]
            linha = "   %s débito %7s Mbit/s" % (rot, fmt_n(d["media"]))
            if (g, "perda_pct") in a and a[(g, "perda_pct")]["n"]:
                linha += "  perda %6s %%  jitter %7s ms" % (fmt_n(a[(g, "perda_pct")]["media"], 2),
                                                           fmt_n(a[(g, "jitter_ms")]["media"]))
            if (g, "retransmissoes") in a and a[(g, "retransmissoes")]["n"]:
                linha += "  retransmissões %s" % fmt_n(a[(g, "retransmissoes")]["media"], 0)
            L.append(linha)
        for s in SONDAS:
            if (s, "rtt_p50_ms") in a:
                L.append("   %-10s RTT p50 %8s ms  p95 %8s ms  perda %6s %%" % (
                    ROTULO[s], fmt_n(a[(s, "rtt_p50_ms")]["media"]), fmt_n(a[(s, "rtt_p95_ms")]["media"]),
                    fmt_n(a[(s, "perda_pct")]["media"], 2)))
        req = []
        if ("voip", "jitter_ms") in a:
            req.append(("VoIP jitter <= %g ms" % LIM_JITTER_MS, a[("voip", "jitter_ms")]["media"], LIM_JITTER_MS))
            req.append(("VoIP perda <= %g %%" % LIM_PERDA_PCT, a[("voip", "perda_pct")]["media"], LIM_PERDA_PCT))
        if ("ef", "rtt_p95_ms") in a:
            req.append(("RTT p95 sonda EF <= %g ms" % LIM_RTT_MS, a[("ef", "rtt_p95_ms")]["media"], LIM_RTT_MS))
        for nome, v, lim in req:
            estado = "sem dados" if v is None else ("cumpre" if v <= lim else "NÃO cumpre")
            L.append("   requisito %-28s %s" % (nome, estado))
        for r in e["reps"]:
            for c, x in r["classes"].items():
                if x["erro"]:
                    L.append("   [AVISO] %s/%s: %s" % (r["rep"], c, x["erro"]))
    return "\n".join(L) + "\n"


def fmt_n(v, n=3):
    return "-" if v is None else "%.*f" % (n, v)


# --------------------------------- Main -------------------------------------
def analisar(exps, saida, graficos=True):
    os.makedirs(saida, exist_ok=True)
    csvs = gerar_csv(exps, saida)
    txt = texto_resumo(exps)
    with open(os.path.join(saida, "resumo.txt"), "w", encoding="utf-8", newline="\n") as fh:
        fh.write(txt)
    sys.stdout.write(txt)
    pngs = gerar_graficos(exps, saida) if graficos else []
    print("Saída: %s" % os.path.abspath(saida))
    for nome, n in csvs:
        print("   %-20s %d linha(s) de dados" % (nome, n))
    for nome in pngs or []:
        print("   %s" % nome)
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description="Análise dos resultados do iperf3 e das sondas de RTT (passo 8).")
    ap.add_argument("pastas", nargs="*", help="pastas do run.sh ou do baseline.sh (cada uma analisada à parte)")
    ap.add_argument("--comparar", nargs="+", metavar="ETIQUETA=PASTA",
                    help="compara várias experiências lado a lado (ex.: baseline=X cadeia=Y)")
    ap.add_argument("-o", "--saida", help="pasta de saída (omissão: <pasta>/analise ou experiments/comparacoes/...)")
    ap.add_argument("--sem-graficos", action="store_true", help="gera só os CSV e o resumo")
    a = ap.parse_args(argv)
    if not a.pastas and not a.comparar:
        ap.print_usage(sys.stderr)
        print("indicar pelo menos uma pasta ou --comparar", file=sys.stderr)
        return 2
    if a.pastas and a.comparar:
        print("usar pastas OU --comparar, não os dois", file=sys.stderr)
        return 2
    rc = 0
    if a.comparar:
        exps = []
        for item in a.comparar:
            if "=" not in item:
                print("--comparar espera ETIQUETA=PASTA (recebido: %s)" % item, file=sys.stderr)
                return 2
            et, p = item.split("=", 1)
            if not re.fullmatch(r"[A-Za-z0-9_.-]+", et):
                print("etiqueta inválida: %r (só letras, números, _ . -)" % et, file=sys.stderr)
                return 2
            if not os.path.isdir(p):
                print("pasta não existe: %s" % p, file=sys.stderr)
                return 2
            e = carregar_experiencia(et, p)
            if not e["reps"]:
                print("[ERRO] sem dados reconhecidos em %s" % p, file=sys.stderr)
                return 1
            exps.append(e)
        saida = a.saida or os.path.join(DIR_COMPARACOES, "%s_%s" % (
            time.strftime("%Y%m%d_%H%M%S"), "_vs_".join(e["etiqueta"] for e in exps)))
        return analisar(exps, saida, not a.sem_graficos)
    if a.saida and len(a.pastas) > 1:
        print("-o só com uma pasta (ou usar --comparar)", file=sys.stderr)
        return 2
    for p in a.pastas:
        if not os.path.isdir(p):
            print("pasta não existe: %s" % p, file=sys.stderr)
            rc = 2
            continue
        e = carregar_experiencia(os.path.basename(os.path.abspath(p)), p)
        if not e["reps"]:
            print("[ERRO] sem dados reconhecidos em %s (esperado voip.json, rtt_*.csv, ... ou r1/, r2/, ...)" % p,
                  file=sys.stderr)
            rc = max(rc, 1)
            continue
        analisar([e], a.saida or os.path.join(p, SAIDA_OMISSAO), not a.sem_graficos)
    return rc


if __name__ == "__main__":
    sys.exit(main())
