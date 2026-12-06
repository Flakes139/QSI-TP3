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
#   iperf FICH [P]    JSON do iperf3 -J: P{ERRO,PROTO,DEBITO,ENVIADO,RECEBIDO,JITTER,PERDA,RETRANS,INTERVALOS}
#                     (DEBITO = Mbit/s recebidos; ENVIADO = Mbit/s enviados; no UDP do
#                     iperf3 3.7 o "sum" é o do emissor, por isso RECEBIDO = ENVIADO x
#                     (1 - PERDA/100) quando não há sum_received; no TCP = DEBITO)
#   sonda FICH [P]    JSON do rtt_probe.py: P{ENVIADOS,RECEBIDOS,PERDA,P50,P95,JITTER}
#   linhas CSV [P]    P{LINHAS} = linhas de dados (sem o cabeçalho)
#   tbf FICH [P]      saída de bottleneck.sh --show: P{TBF_PKT,TBF_DROP}
#   intruso FICH [P]  intruso.txt: P{PASSARAM,BLOQUEADAS}
#   dscp FICH SERV DSCP [P]  captura do verificar_dscp.py, serviço SERV (ex. udp/5201)
#                     com DSCP esperado (ex. EF): P{PACOTES,CERTOS,ERRADOS,MARCAS,ECN}
#   tc_classe FICH CLASSID [P]  `tc -s class show`: classe htb CLASSID (ex. 1:10):
#                     P{PACOTES,BYTES,DESCARTES,OVERLIMITS}
#   tc_police FICH [P] `tc -s filter show`: estatísticas da 1.ª ação police:
#                     P{PACOTES,BYTES,DESCARTES,OVERLIMITS,TAXA}
#   classificador FICH [P]  estatísticas do classifier.py: P{ESTADO,MOTOR,TOTAL,EF,AF41,BE,
#                     REMARCADOS,ERROS,MEDIA_US,P95_US,MAX_US}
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
    r = {"ERRO": "", "PROTO": "", "DEBITO": None, "ENVIADO": None, "RECEBIDO": None, "JITTER": None,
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
    if r["PROTO"] == "TCP" or "sum_received" in end:
        r["RECEBIDO"] = r["DEBITO"]
    elif r["ENVIADO"] is not None and _num(r["PERDA"]) is not None:
        r["RECEBIDO"] = r["ENVIADO"] * (1 - r["PERDA"] / 100.0)
    return r


def _ler(caminho):
    try:
        with open(caminho, encoding="utf-8", errors="replace") as fh:
            return fh.read()
    except OSError:
        return ""


# "pkt" nas qdiscs/classes, "pkts" nas ações (ex.: police em `tc -s filter show`)
_SENT = r"Sent (\d+) bytes (\d+) pkts? \(dropped (\d+), overlimits (\d+)"


def tc_classe(caminho, classid):
    """Contadores de uma classe htb na saída de `tc -s class show`."""
    m = re.search(r"^class htb " + re.escape(classid) + r" [^\n]*\n\s*" + _SENT, _ler(caminho), re.M)
    if not m:
        return {"PACOTES": None, "BYTES": None, "DESCARTES": None, "OVERLIMITS": None}
    return {"PACOTES": int(m.group(2)), "BYTES": int(m.group(1)), "DESCARTES": int(m.group(3)),
            "OVERLIMITS": int(m.group(4))}


def tc_police(caminho):
    """Estatísticas da 1.ª ação police na saída de `tc -s filter show`."""
    txt = _ler(caminho)
    i = txt.find("police")
    r = {"PACOTES": None, "BYTES": None, "DESCARTES": None, "OVERLIMITS": None, "TAXA": ""}
    if i < 0:
        return r
    t = re.search(r"police \S+ rate (\S+)", txt[i:])
    m = re.search(_SENT, txt[i:])
    if t:
        r["TAXA"] = t.group(1)
    if m:
        r.update(PACOTES=int(m.group(2)), BYTES=int(m.group(1)), DESCARTES=int(m.group(3)),
                 OVERLIMITS=int(m.group(4)))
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


def _json(caminho):
    try:
        with open(caminho, encoding="utf-8") as fh:
            return json.load(fh)
    except Exception:
        return None


def dscp(caminho, servico, esperado):
    """Captura do verificar_dscp.py: pacotes do serviço, quantos com o DSCP esperado, marcas e ECN."""
    r = {"PACOTES": None, "CERTOS": None, "ERRADOS": None, "MARCAS": "", "ECN": ""}
    d = _json(caminho)
    if d is None:
        return r
    s = d.get("por_servico", {}).get(servico)
    if s is None:
        r.update(PACOTES=0, CERTOS=0, ERRADOS=0)
        return r
    marcas = s.get("dscp", {})
    certos = marcas.get(esperado, 0)
    r.update(PACOTES=s.get("pacotes", 0), CERTOS=certos, ERRADOS=s.get("pacotes", 0) - certos,
             MARCAS=",".join("%s:%d" % kv for kv in sorted(marcas.items())),
             ECN=",".join("%s:%d" % kv for kv in sorted(s.get("ecn", {}).items())))
    return r


def classificador(caminho):
    """Estatísticas do classifier.py (/tmp/qsi-cls/<nó>.json)."""
    r = {"ESTADO": "", "MOTOR": "", "TOTAL": None, "EF": None, "AF41": None, "BE": None,
         "REMARCADOS": None, "ERROS": None, "MEDIA_US": None, "P95_US": None, "MAX_US": None}
    d = _json(caminho)
    if d is None:
        return r
    cl = d.get("classes", {})
    t = d.get("tempo_processamento_us", {}) or {}
    r.update(ESTADO=d.get("estado", ""), MOTOR=d.get("motor", ""), TOTAL=d.get("pacotes_total"),
             EF=cl.get("EF", {}).get("pacotes", 0), AF41=cl.get("AF41", {}).get("pacotes", 0),
             BE=cl.get("BE", {}).get("pacotes", 0),
             REMARCADOS=sum(c.get("remarcados", 0) for c in cl.values()), ERROS=d.get("erros"),
             MEDIA_US=t.get("media"), P95_US=t.get("p95"), MAX_US=t.get("max"))
    return r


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
    elif cmd == "dscp":
        if len(a) < 4:
            print("uso: util.py dscp FICH SERVICO DSCP_ESPERADO [PREFIXO]", file=sys.stderr)
            return 2
        r, pref = dscp(a[1], a[2], a[3]), (a[4] if len(a) > 4 else "")
    elif cmd == "tc_classe":
        if len(a) < 3:
            print("uso: util.py tc_classe FICH CLASSID [PREFIXO]", file=sys.stderr)
            return 2
        r, pref = tc_classe(a[1], a[2]), (a[3] if len(a) > 3 else "")
    else:
        f = {"iperf": iperf, "sonda": sonda, "linhas": linhas, "tbf": tbf, "intruso": intruso,
             "classificador": classificador, "tc_police": tc_police}.get(cmd)
        if f is None:
            print("subcomando desconhecido: %s" % cmd, file=sys.stderr)
            return 2
        r, pref = f(a[1]), (a[2] if len(a) > 2 else "")
    for k, v in r.items():
        print("%s%s=%s" % (pref, k, shlex.quote(fmt(v))))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
