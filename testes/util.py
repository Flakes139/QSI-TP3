#!/usr/bin/env python3
# =============================================================================
# util.py — Extração de métricas para a bateria de testes (passo 8a)
#
# Corre na VM (fora dos nós), chamado pelos testes/TXX_*.sh através de
# `metricas` (testes/lib.sh). Só biblioteca padrão (Python 3.7+). Escreve
# atribuições de shell (NOME='valor'), para usar com eval:
#     eval "$(python3 testes/util.py iperf voip.json VOIP_)"
#
# Subcomandos (o último argumento opcional é um prefixo dos nomes):
#   iperf FICH [P]    JSON do iperf3 -J: P{ERRO,PROTO,DEBITO,ENVIADO,JITTER,PERDA,RETRANS,INTERVALOS}
#                     (DEBITO = Mbit/s recebidos; ENVIADO = Mbit/s enviados)
#   sonda FICH [P]    JSON do rtt_probe.py: P{ENVIADOS,RECEBIDOS,PERDA,P50,P95,JITTER}
#   linhas CSV [P]    P{LINHAS} = linhas de dados (sem o cabeçalho)
#   tbf FICH [P]      saída de bottleneck.sh --show: P{TBF_PKT,TBF_DROP}
#   intruso FICH [P]  intruso.txt: P{PASSARAM,BLOQUEADAS}
#   razao V1 V2 ...   RAZAO = max/min dos valores (vazio se algum faltar ou for <= 0)
# Valores em falta ficam vazios.
# =============================================================================

import json
import re
import shlex
import sys


def _num(x):
    return x if isinstance(x, (int, float)) and not isinstance(x, bool) else None


def _campo(end, chave, fontes):
    for f in fontes:
        v = end.get(f, {}).get(chave)
        if v is not None:
            return v
    return None


def iperf(caminho):
    r = {"ERRO": "", "PROTO": "", "DEBITO": None, "ENVIADO": None, "JITTER": None,
         "PERDA": None, "RETRANS": None, "INTERVALOS": 0}
    try:
        with open(caminho, encoding="utf-8") as fh:
            d = json.load(fh)
    except Exception as e:
        r["ERRO"] = "JSON inválido ou em falta (%s)" % e
        return r
    if "error" in d:
        r["ERRO"] = str(d["error"])
    r["PROTO"] = d.get("start", {}).get("test_start", {}).get("protocol", "")
    end = d.get("end", {})
    r["INTERVALOS"] = len(d.get("intervals", []))
    if r["PROTO"] == "TCP":
        rx = end.get("sum_received", {}).get("bits_per_second")
        tx = end.get("sum_sent", {}).get("bits_per_second")
        r["RETRANS"] = end.get("sum_sent", {}).get("retransmits")
    else:
        rx = _campo(end, "bits_per_second", ["sum_received", "sum"])
        tx = _campo(end, "bits_per_second", ["sum_sent", "sum"])
        r["JITTER"] = _campo(end, "jitter_ms", ["sum_received", "sum"])
        r["PERDA"] = _campo(end, "lost_percent", ["sum_received", "sum"])
    r["DEBITO"] = None if _num(rx) is None else rx / 1e6
    r["ENVIADO"] = None if _num(tx) is None else tx / 1e6
    return r


def sonda(caminho):
    r = {"ENVIADOS": None, "RECEBIDOS": None, "PERDA": None, "P50": None, "P95": None, "JITTER": None}
    try:
        with open(caminho, encoding="utf-8") as fh:
            d = json.load(fh)
    except Exception:
        return r
    rtt = d.get("rtt_ms", {}) or {}
    r.update(ENVIADOS=d.get("enviados"), RECEBIDOS=d.get("recebidos"), PERDA=d.get("perda_pct"),
             P50=rtt.get("p50"), P95=rtt.get("p95"), JITTER=d.get("jitter_ms"))
    return r


def linhas(caminho):
    try:
        with open(caminho, encoding="utf-8") as fh:
            n = sum(1 for l in fh if l.strip())
        return {"LINHAS": max(n - 1, 0)}
    except OSError:
        return {"LINHAS": None}


def tbf(caminho):
    try:
        with open(caminho, encoding="utf-8", errors="replace") as fh:
            txt = fh.read()
    except OSError:
        txt = ""
    m = re.search(r"qdisc tbf .*?Sent (\d+) bytes (\d+) pkt \(dropped (\d+)", txt, re.S)
    if not m:
        return {"TBF_PKT": None, "TBF_DROP": None}
    return {"TBF_PKT": int(m.group(2)), "TBF_DROP": int(m.group(3))}


def intruso(caminho):
    try:
        with open(caminho, encoding="utf-8", errors="replace") as fh:
            txt = fh.read()
    except OSError:
        txt = ""
    m = re.search(r"=== Resumo: (\d+) tentativa\(s\) passaram, (\d+) bloqueada", txt)
    if not m:
        return {"PASSARAM": None, "BLOQUEADAS": None}
    return {"PASSARAM": int(m.group(1)), "BLOQUEADAS": int(m.group(2))}


def razao(valores):
    try:
        v = [float(x) for x in valores]
    except ValueError:
        return {"RAZAO": None}
    if not v or min(v) <= 0:
        return {"RAZAO": None}
    return {"RAZAO": max(v) / min(v)}


def fmt(v):
    if v is None:
        return ""
    if isinstance(v, float):
        return "%.4f" % v
    return str(v)


def main(a):
    if len(a) < 2:
        print("uso: util.py iperf|sonda|linhas|tbf|intruso FICH [PREFIXO] | razao V1 V2 ...", file=sys.stderr)
        return 2
    cmd = a[0]
    if cmd == "razao":
        r, pref = razao(a[1:]), ""
    else:
        f = {"iperf": iperf, "sonda": sonda, "linhas": linhas, "tbf": tbf, "intruso": intruso}.get(cmd)
        if f is None:
            print("subcomando desconhecido: %s" % cmd, file=sys.stderr)
            return 2
        r, pref = f(a[1]), (a[2] if len(a) > 2 else "")
    for k, v in r.items():
        print("%s%s=%s" % (pref, k, shlex.quote(fmt(v))))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
