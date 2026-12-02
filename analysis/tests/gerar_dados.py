#!/usr/bin/env python3
# =============================================================================
# gerar_dados.py — Dados FICTÍCIOS com a estrutura das pastas reais (fixture do passo 8)
#
# Corre em qualquer máquina com Python 3.7+ (só biblioteca padrão). Gera, na
# pasta indicada:
#   baseline/   como scripts/baseline.sh: meta.txt, tbf_antes.txt, tbf_r1.txt,
#               tbf_r2.txt, r1/ e r2/ (cada uma como uma pasta do run.sh)
#   run/        como traffic/run.sh: voip.json, video.json, bulk.json,
#               rtt_<classe>.csv/.json, meta.txt (com fila curta: "cadeia")
# Os JSON imitam o iperf3 3.7 (Ubuntu 20.04): UDP com end.sum, TCP com
# end.sum_sent/sum_received, intervalos de 1 s. Os números NÃO são medições.
#
#     python3 analysis/tests/gerar_dados.py /tmp/fixture
# =============================================================================

import json
import os
import random
import sys

DURACAO = 20          # s de medição
AVANCO = 5            # o bulk começa antes
TAXA_SONDA = 20       # pkt/s


def iperf_udp(t0, dur, mbps, jitter, perda):
    iv = [{"streams": [{"start": i, "end": i + 1.0, "bits_per_second": mbps * 1e6 * random.uniform(0.97, 1.03),
                        "packets": 80}],
           "sum": {"start": float(i), "end": i + 1.0, "seconds": 1.0, "bytes": int(mbps * 1e6 / 8),
                   "bits_per_second": mbps * 1e6 * random.uniform(0.97, 1.03), "packets": 80, "omitted": False}}
          for i in range(dur)]
    pk = int(mbps * 1e6 / 8 / 160 * dur)
    return {"start": {"timestamp": {"time": "x", "timesecs": t0},
                      "test_start": {"protocol": "UDP", "num_streams": 1, "duration": dur}},
            "intervals": iv,
            "end": {"sum": {"start": 0, "end": dur, "seconds": float(dur), "bytes": int(mbps * 1e6 / 8 * dur),
                            "bits_per_second": mbps * 1e6 * (1 - perda / 100), "jitter_ms": jitter,
                            "lost_packets": int(pk * perda / 100), "packets": pk, "lost_percent": perda}}}


def iperf_tcp(t0, dur, mbps):
    iv = []
    for i in range(dur):
        b = mbps * 1e6 * random.uniform(0.8, 1.2)
        iv.append({"streams": [{"start": i, "end": i + 1.0, "bits_per_second": b, "retransmits": random.randint(0, 3),
                                "snd_cwnd": random.randint(90000, 130000), "rtt": random.randint(40000, 90000)}],
                   "sum": {"start": float(i), "end": i + 1.0, "seconds": 1.0, "bytes": int(b / 8),
                           "bits_per_second": b, "retransmits": random.randint(0, 3), "omitted": False}})
    return {"start": {"timestamp": {"time": "x", "timesecs": t0},
                      "test_start": {"protocol": "TCP", "num_streams": 1, "duration": dur}},
            "intervals": iv,
            "end": {"sum_sent": {"seconds": float(dur), "bits_per_second": mbps * 1.02e6, "retransmits": 25},
                    "sum_received": {"seconds": float(dur), "bits_per_second": mbps * 1e6}}}


def sonda(pasta, classe, t0, rtt_base, perda):
    linhas, rtts = [], []
    for k in range(DURACAO * TAXA_SONDA):
        t = k / TAXA_SONDA
        r = None if random.random() < perda / 100 else max(0.3, random.gauss(rtt_base, rtt_base * 0.15))
        if r is not None:
            rtts.append(r)
        linhas.append("%d,%.6f,%.6f,%s" % (k, t, t0 + t, "" if r is None else "%.3f" % r))
    with open(os.path.join(pasta, "rtt_%s.csv" % classe), "w", encoding="utf-8", newline="\n") as fh:
        fh.write("seq,t_envio_s,t_envio_unix,rtt_ms\n" + "\n".join(linhas) + "\n")
    o = sorted(rtts)
    js = {"classe": classe, "origem": "PC-x", "porta": {"ef": 5211, "af41": 5212, "be": 5213}[classe],
          "inicio_unix": t0, "enviados": len(linhas), "recebidos": len(o),
          "perdidos": len(linhas) - len(o), "perda_pct": round(100 * (len(linhas) - len(o)) / len(linhas), 3),
          "rtt_ms": {"min": o[0], "media": sum(o) / len(o), "p50": o[len(o) // 2], "p95": o[int(len(o) * .95)],
                     "p99": o[int(len(o) * .99)], "max": o[-1]},
          "jitter_ms": rtt_base * 0.1}
    with open(os.path.join(pasta, "rtt_%s.json" % classe), "w", encoding="utf-8", newline="\n") as fh:
        json.dump(js, fh, indent=2)


def repeticao(pasta, t0, rtt_be, perda_voip, fila_curta=False):
    os.makedirs(pasta, exist_ok=True)
    tm = t0 + AVANCO
    w = lambda n, d: json.dump(d, open(os.path.join(pasta, n), "w", encoding="utf-8", newline="\n"))
    w("bulk.json", iperf_tcp(t0, DURACAO + AVANCO + 2, 4.3))
    w("voip.json", iperf_udp(tm, DURACAO, 0.1, 0.3 if fila_curta else 4.5, perda_voip))
    w("video.json", iperf_udp(tm, DURACAO, 5.0, 0.8 if fila_curta else 3.0, 0.2 if fila_curta else 2.5))
    for c, f in [("ef", 0.02 if fila_curta else 1), ("af41", 0.1 if fila_curta else 1), ("be", 1)]:
        sonda(pasta, c, tm + 0.3, rtt_be * f if fila_curta else rtt_be, 0.0 if c == "ef" and fila_curta else 1.0)
    with open(os.path.join(pasta, "meta.txt"), "w", encoding="utf-8", newline="\n") as fh:
        fh.write("Data:           2026-12-01 10:00:00\nEtiqueta:       ficticio\nDuração:        %d s\n" % DURACAO)


def main(destino):
    random.seed(1)
    b = os.path.join(destino, "baseline")
    os.makedirs(b, exist_ok=True)
    tbf = "tc -s qdisc show dev eth1 (R4-Monitor):\n  qdisc tbf 8001: root refcnt 2 rate 10Mbit burst 15Kb lat 100.0ms\n" \
          "   Sent %d bytes %d pkt (dropped %d, overlimits 0 requeues 0)\n"
    open(os.path.join(b, "tbf_antes.txt"), "w", encoding="utf-8", newline="\n").write(tbf % (0, 0, 0))
    open(os.path.join(b, "tbf_r1.txt"), "w", encoding="utf-8", newline="\n").write(tbf % (30000000, 20000, 150))
    open(os.path.join(b, "tbf_r2.txt"), "w", encoding="utf-8", newline="\n").write(tbf % (60000000, 41000, 320))
    open(os.path.join(b, "meta.txt"), "w", encoding="utf-8", newline="\n").write("Experiência:    baseline (FICTÍCIO)\n")
    repeticao(os.path.join(b, "r1"), 1764583200, 80.0, 2.0)
    repeticao(os.path.join(b, "r2"), 1764583300, 85.0, 3.0)
    repeticao(os.path.join(destino, "run"), 1764583400, 60.0, 0.0, fila_curta=True)
    print("Dados fictícios em %s (baseline/ e run/)" % os.path.abspath(destino))
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print("uso: gerar_dados.py <pasta de destino>", file=sys.stderr)
        sys.exit(2)
    sys.exit(main(sys.argv[1]))
