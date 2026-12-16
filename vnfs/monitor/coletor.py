#!/usr/bin/env python3
# =============================================================================
# coletor.py — Grava as métricas do exporter do R4 em CSV durante uma
#              experiência (VNF Monitorização, passo 14)
#
# Dá séries temporais para o relatório mesmo sem Prometheus/Grafana. Python
# 3.7+, só biblioteca padrão. Vai buscar /metrics de INTERVALO em INTERVALO
# segundos, durante DURACAO segundos (ou até Ctrl+C / SIGTERM), por um de
# dois caminhos:
#   --vcmd SESSAO   na VM, FORA dos nós (root): `vcmd -c SESSAO/R4-Monitor --
#                   python3 exporter.py obter` (o mesmo caminho do proxy)
#   --url URL       HTTP direto (no terminal do R4: http://127.0.0.1:9100/metrics;
#                   na VM, com o proxy: http://127.0.0.1:9101/metrics)
#
# Normalmente é chamado por `monitor.sh recolher` ou por `traffic/run.sh
# --monitor`. À mão:
#   sudo python3 /home/core/qsi/vnfs/monitor/coletor.py --vcmd /tmp/pycore.N -t 30 -o /home/core/qsi/experiments/monitor/x
#   python3 /home/core/qsi/vnfs/monitor/coletor.py --url http://127.0.0.1:9101/metrics -t 30 -o /tmp/mon
#
# Saída em DIR:
#   metricas.csv   formato longo (tidy), uma linha por amostra e série:
#                  t_s,t_unix,metrica,labels,valor   (labels "k=v;k=v", ordenados)
#   debito.csv     uma linha por intervalo entre amostras: t_s,dt_s, Mbit/s por
#                  classe DSCP na interface OIF (bytes IP das regras QOS_MON),
#                  soma das classes, Mbit/s tx da OIF (/proc/net/dev, com
#                  Ethernet), descartes do tbf no intervalo e fila do tbf
#   resumo.txt     amostras, médias por classe e descartes do tbf (também no ecrã)
# Os ficheiros são escritos à medida (flush), por isso um SIGTERM não perde dados.
#
# Código de saída: 0 com pelo menos 2 amostras, 1 sem amostras suficientes,
# 2 erro de utilização.
# =============================================================================

import argparse
import csv
import os
import re
import signal
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import exporter  # noqa: E402  (mesma pasta: obter_url, obter_vcmd)

# ------------------------------- Parâmetros ---------------------------------
NO = "R4-Monitor"
PORTA = 9100                      # porta do exporter dentro do R4
INTERVALO = 1.0                   # s entre amostras
DURACAO = 30.0                    # s (0 = até Ctrl+C / SIGTERM)
OIF = "eth1"                      # interface de saída do R4 para o Servidor (gargalo)
ORDEM_CLASSES = ["EF", "AF41", "BE"]
# ----------------------------------------------------------------------------

_parar = False
_LINHA_RE = re.compile(r'^([a-zA-Z_:][a-zA-Z0-9_:]*)(?:\{(.*)\})?\s+(\S+)(?:\s+-?\d+)?\s*$')
_LABEL_RE = re.compile(r'([a-zA-Z_][a-zA-Z0-9_]*)="((?:[^"\\]|\\.)*)"')


def _sinal(signum, frame):
    global _parar
    _parar = True


def parse_prom(txt):
    """Texto do Prometheus -> lista de (nome, {labels}, valor float). Ignora comentários."""
    res = []
    for linha in txt.splitlines():
        if not linha.strip() or linha.startswith("#"):
            continue
        m = _LINHA_RE.match(linha)
        if not m:
            continue
        labels = {}
        if m.group(2):
            for k, v in _LABEL_RE.findall(m.group(2)):
                labels[k] = v.replace('\\"', '"').replace("\\n", "\n").replace("\\\\", "\\")
        try:
            res.append((m.group(1), labels, float(m.group(3))))
        except ValueError:
            continue
    return res


def _valor(amostras, nome, **labels):
    for n, lab, v in amostras:
        if n == nome and all(lab.get(k) == w for k, w in labels.items()):
            return v
    return None


def _classes(amostras, oif):
    cl = {lab.get("class") for n, lab, v in amostras if n == "qos_class_bytes_total" and lab.get("oif") == oif}
    cl.discard(None)
    return [c for c in ORDEM_CLASSES if c in cl] + sorted(cl - set(ORDEM_CLASSES))


def _obter(args):
    if args.url:
        return exporter.obter_url(args.url, timeout=5.0)
    return exporter.obter_vcmd(args.vcmd, args.no, args.porta)


def _mbps(b0, b1, dt):
    if b0 is None or b1 is None or dt <= 0 or b1 < b0:
        return None
    return (b1 - b0) * 8 / dt / 1e6


def _fmt(v, nd=4):
    return "" if v is None else ("%.*f" % (nd, v) if isinstance(v, float) else str(v))


def main(argv=None):
    ap = argparse.ArgumentParser(description="Coletor das métricas do R4 para CSV (passo 14)")
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--vcmd", metavar="SESSAO", help="sessão CORE (/tmp/pycore.N): obter via vcmd no R4")
    g.add_argument("--url", help="URL /metrics (exporter no R4 ou proxy na VM)")
    ap.add_argument("--no", default=NO, help="nó do exporter (omissão: %(default)s)")
    ap.add_argument("--porta", type=int, default=PORTA, help="porta do exporter no nó (omissão: %(default)s)")
    ap.add_argument("-t", "--duracao", type=float, default=DURACAO, help="s; 0 = até Ctrl+C (omissão: %(default)s)")
    ap.add_argument("-i", "--intervalo", type=float, default=INTERVALO, help="s entre amostras (omissão: %(default)s)")
    ap.add_argument("-o", "--saida", required=True, help="pasta de saída (criada se não existir)")
    ap.add_argument("--oif", default=OIF, help="interface das classes e do tbf em debito.csv (omissão: %(default)s)")
    args = ap.parse_args(argv)
    if args.intervalo <= 0 or args.duracao < 0:
        print("intervalo > 0 e duração >= 0", file=sys.stderr)
        return 2

    os.makedirs(args.saida, exist_ok=True)
    signal.signal(signal.SIGTERM, _sinal)
    signal.signal(signal.SIGINT, _sinal)

    f_long = open(os.path.join(args.saida, "metricas.csv"), "w", newline="", encoding="utf-8")
    f_deb = open(os.path.join(args.saida, "debito.csv"), "w", newline="", encoding="utf-8")
    w_long, w_deb = csv.writer(f_long), csv.writer(f_deb)
    w_long.writerow(["t_s", "t_unix", "metrica", "labels", "valor"])

    t0 = time.monotonic()
    t0_unix = time.time()
    fonte = args.url or ("vcmd %s/%s" % (args.vcmd, args.no))
    print("coletor: %s a cada %.1f s, %s -> %s" % (fonte, args.intervalo,
          ("%.0f s" % args.duracao) if args.duracao else "até Ctrl+C", args.saida), file=sys.stderr, flush=True)

    n_ok = n_falhas = 0
    ultimo_erro = ""
    ant = None                 # (t_s, amostras) anterior
    prim = None                # primeira amostra
    classes = None
    proximo = t0
    while not _parar:
        agora = time.monotonic()
        if args.duracao and agora - t0 > args.duracao + 1e-6:
            break
        if agora < proximo:
            time.sleep(min(0.1, proximo - agora))
            continue
        proximo += args.intervalo
        try:
            txt = _obter(args)
        except Exception as e:
            n_falhas += 1
            ultimo_erro = str(e)
            continue
        t_s = time.monotonic() - t0
        t_unix = time.time()
        am = parse_prom(txt)
        n_ok += 1
        for nome, lab, v in am:
            if not nome.startswith("qos_"):
                continue
            w_long.writerow(["%.3f" % t_s, "%.3f" % t_unix, nome,
                             ";".join("%s=%s" % kv for kv in sorted(lab.items())), _fmt(v, 6)])
        f_long.flush()
        if classes is None:
            classes = _classes(am, args.oif) or list(ORDEM_CLASSES)
            w_deb.writerow(["t_s", "t_unix", "dt_s"] + ["%s_mbps" % c.lower() for c in classes] +
                           ["classes_mbps", "%s_tx_mbps" % args.oif, "tbf_descartes", "tbf_backlog_bytes",
                            "tbf_backlog_pacotes"])
        if ant is not None:
            dt = t_s - ant[0]
            vals = [_mbps(_valor(ant[1], "qos_class_bytes_total", **{"class": c, "oif": args.oif}),
                          _valor(am, "qos_class_bytes_total", **{"class": c, "oif": args.oif}), dt) for c in classes]
            soma = None if any(v is None for v in vals) else sum(vals)
            tx = _mbps(_valor(ant[1], "qos_iface_bytes_total", iface=args.oif, dir="tx"),
                       _valor(am, "qos_iface_bytes_total", iface=args.oif, dir="tx"), dt)
            d0 = _valor(ant[1], "qos_tbf_dropped_total", iface=args.oif)
            d1 = _valor(am, "qos_tbf_dropped_total", iface=args.oif)
            dd = None if d0 is None or d1 is None or d1 < d0 else int(d1 - d0)
            bb = _valor(am, "qos_tbf_backlog_bytes", iface=args.oif)
            bp = _valor(am, "qos_tbf_backlog_packets", iface=args.oif)
            w_deb.writerow(["%.3f" % t_s, "%.3f" % t_unix, "%.3f" % dt] + [_fmt(v) for v in vals] +
                           [_fmt(soma), _fmt(tx), _fmt(dd), _fmt(None if bb is None else int(bb)),
                            _fmt(None if bp is None else int(bp))])
            f_deb.flush()
        else:
            prim = (t_s, am)
        ant = (t_s, am)

    f_long.close()
    f_deb.close()

    linhas = ["Coletor (passo 14): %s" % fonte,
              "Início:      %s" % time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(t0_unix)),
              "Amostras:    %d com sucesso, %d falhadas (intervalo %.1f s)" % (n_ok, n_falhas, args.intervalo)]
    if n_falhas and ultimo_erro:
        linhas.append("Último erro: %s" % ultimo_erro)
    if prim is not None and ant is not None and ant[0] > prim[0]:
        dt = ant[0] - prim[0]
        linhas.append("Período:     %.1f s" % dt)
        partes = []
        for c in classes or []:
            v = _mbps(_valor(prim[1], "qos_class_bytes_total", **{"class": c, "oif": args.oif}),
                      _valor(ant[1], "qos_class_bytes_total", **{"class": c, "oif": args.oif}), dt)
            partes.append("%s %s" % (c, "-" if v is None else "%.3f" % v))
        linhas.append("Média %s:  %s Mbit/s (bytes IP por classe DSCP)" % (args.oif, ", ".join(partes)))
        tx = _mbps(_valor(prim[1], "qos_iface_bytes_total", iface=args.oif, dir="tx"),
                   _valor(ant[1], "qos_iface_bytes_total", iface=args.oif, dir="tx"), dt)
        linhas.append("Média %s tx: %s Mbit/s (/proc/net/dev)" % (args.oif, "-" if tx is None else "%.3f" % tx))
        d0 = _valor(prim[1], "qos_tbf_dropped_total", iface=args.oif)
        d1 = _valor(ant[1], "qos_tbf_dropped_total", iface=args.oif)
        linhas.append("tbf %s:    %s descarte(s) no período" % (args.oif, "-" if d0 is None or d1 is None else int(d1 - d0)))
    txt = "\n".join(linhas) + "\n"
    with open(os.path.join(args.saida, "resumo.txt"), "w", encoding="utf-8") as fh:
        fh.write(txt)
    sys.stdout.write(txt)
    return 0 if n_ok >= 2 else 1


if __name__ == "__main__":
    sys.exit(main())
