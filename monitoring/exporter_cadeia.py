#!/usr/bin/env python3
# =============================================================================
# exporter_cadeia.py — métricas da cadeia para o Prometheus (passo 14b)
#
# Corre na VM, FORA dos nós (root, precisa do vcmd). Serve /metrics na porta
# 9102. Completa o exporter do R4 (porta 9101, vnfs/monitor/exporter.py), que
# só vê o R4. A cada pedido (scrape) vai buscar aos nós, em paralelo:
#
#   nó              o quê                                   métricas
#   R2-Classifier   /tmp/qsi-cls/R2-Classifier.json         qsi_r2_*
#   R3-Policer      tc -s class/qdisc/filter da eth1        qsi_r3_*
#   R4-Monitor      tc -s qdisc da eth1 (tbf do gargalo)    qsi_gargalo_*
#   PC-VoIP/Video/  /tmp/qsi-rtt/vivo_<classe>.json         qsi_sonda_*
#   Bulk            (escrito pela sonda: rtt_probe.py --vivo)
#
# Funciona com e sem as VNFs ativas: sem elas, o R2 e o R3 aparecem com
# qsi_vnf_ativa 0, mas o gargalo e as sondas continuam a dar dados. Assim o
# painel mostra a diferença entre baseline e QoS no mesmo gráfico.
# A sessão CORE é procurada em cada pedido (o /tmp/pycore.* mais recente), por
# isso reiniciar a sessão não obriga a reiniciar o exporter.
#
#   sudo python3 monitoring/exporter_cadeia.py servir [--daemon]
#   sudo python3 monitoring/exporter_cadeia.py uma-vez      # imprime e sai
#   sudo python3 monitoring/exporter_cadeia.py estado | parar
# Normalmente é arrancado por monitoring/monitoring.sh ativar.
# =============================================================================

import argparse
import glob
import json
import os
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

# reutiliza o formato Prometheus, os parsers do tc e o servidor HTTP do exporter do R4
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "vnfs", "monitor"))
import exporter as r4  # noqa: E402

# ------------------------------- Parâmetros ---------------------------------
PORTA = 9102
ENDERECO = "0.0.0.0"
NO_R2, NO_R3, NO_R4 = "R2-Classifier", "R3-Policer", "R4-Monitor"
IFACE = "eth1"                                      # saída do R3 e do R4 (sentido PCs -> Servidor)
CLASSES_R3 = {"1:10": "EF", "1:20": "AF41", "1:30": "BE", "1:1": "total"}   # policer.sh
SONDAS = {"ef": "PC-VoIP", "af41": "PC-Video", "be": "PC-Bulk"}             # traffic/run.sh
VIVO = "/tmp/qsi-rtt/vivo_%s.json"
CLS_JSON = "/tmp/qsi-cls/%s.json" % NO_R2
VELHO_S = 5          # estado de sonda/classificador mais antigo do que isto = parado
TIMEOUT = 2.5        # s por vcmd (menos do que o scrape_timeout de 3 s)
PIDFILE = "/tmp/qsi-mon/cadeia.pid"
LOGFILE = "/tmp/qsi-mon/cadeia.log"
# ----------------------------------------------------------------------------


def sessao():
    s = sorted(glob.glob("/tmp/pycore.*"), key=lambda d: int(d.rsplit(".", 1)[1]) if d.rsplit(".", 1)[1].isdigit() else -1)
    return s[-1] if s else None


def no(sess, nome, *cmd):
    """Corre um comando num nó do CORE e devolve o stdout ('' se falhar)."""
    if not sess or not os.path.exists(os.path.join(sess, nome)):
        return ""
    try:
        r = subprocess.run(["vcmd", "-c", os.path.join(sess, nome), "--", "env", "LC_ALL=C"] + list(cmd),
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL,
                           timeout=TIMEOUT, universal_newlines=True)
        return r.stdout if r.returncode == 0 else ""
    except (OSError, subprocess.TimeoutExpired):
        return ""


def ler_json(txt):
    try:
        return json.loads(txt)
    except ValueError:
        return None


# ------------------------------ Parsers -------------------------------------

def parse_classes_htb(txt):
    """`tc -s class show` -> {classid: {bytes, pacotes}} (só htb)."""
    res, atual = {}, None
    for linha in txt.splitlines():
        p = linha.split()
        if len(p) >= 3 and p[0] == "class" and p[1] == "htb":
            atual = p[2]
            continue
        m = r4._SENT_RE.search(linha)
        if m and atual and atual not in res:
            res[atual] = {"bytes": int(m.group(1)), "pacotes": int(m.group(2))}
    return res


def parse_police(txt):
    """`tc -s filter show` -> {enviados_bytes, enviados_pacotes, descartados} da 1.ª ação police."""
    em_police = False
    for linha in txt.splitlines():
        if re.search(r"\bpolice\b", linha):
            em_police = True
            continue
        m = r4._SENT_RE.search(linha)
        if em_police and m:
            return {"bytes": int(m.group(1)), "pacotes": int(m.group(2)), "descartados": int(m.group(3))}
    return None


# ------------------------------ Recolha -------------------------------------

def recolher():
    sess = sessao()
    f = r4.Familias()
    with ThreadPoolExecutor(max_workers=8) as ex:
        fut = {
            "r3": ex.submit(no, sess, NO_R3, "sh", "-c",
                            "tc -s class show dev %s; echo '#QDISC'; tc -s qdisc show dev %s; "
                            "echo '#FILTRO'; tc -s filter show dev %s" % (IFACE, IFACE, IFACE)),
            "r4": ex.submit(no, sess, NO_R4, "tc", "-s", "qdisc", "show", "dev", IFACE),
            "r2": ex.submit(no, sess, NO_R2, "cat", CLS_JSON),
        }
        for c, n in SONDAS.items():
            fut["sonda_" + c] = ex.submit(no, sess, n, "cat", VIVO % c)
        out = {k: v.result() for k, v in fut.items()}
    agora = time.time()

    # R3: classes htb, filas (pfifo das folhas) e police do AF41
    txt = out["r3"]
    classes_txt, _, resto = txt.partition("#QDISC")
    qdisc_txt, _, filtro_txt = resto.partition("#FILTRO")
    classes = parse_classes_htb(classes_txt)
    folhas = {q["parent"]: q for q in r4.parse_tc_qdisc(qdisc_txt) if q["parent"] in CLASSES_R3}
    htb_ativo = 1 if any(k in classes for k in ("1:10", "1:20", "1:30")) else 0
    for cid, nome in CLASSES_R3.items():
        c = classes.get(cid)
        if c:
            f.add("qsi_r3_class_bytes_total", "counter", "Bytes enviados por classe HTB do R3 (eth1)", c["bytes"], classe=nome)
            f.add("qsi_r3_class_packets_total", "counter", "Pacotes enviados por classe HTB do R3", c["pacotes"], classe=nome)
        q = folhas.get(cid)
        if q:
            f.add("qsi_r3_fila_dropped_total", "counter", "Pacotes descartados na fila (pfifo) da classe", q["dropped"], classe=nome)
            f.add("qsi_r3_fila_backlog_packets", "gauge", "Pacotes em fila na classe", q["backlog_packets"], classe=nome)
    pol = parse_police(filtro_txt)
    if pol:
        f.add("qsi_r3_police_dropped_total", "counter", "Pacotes descartados pelo police do AF41 (acima do contrato)", pol["descartados"])

    # R4: tbf do gargalo (existe com e sem VNFs)
    for q in r4.parse_tc_qdisc(out["r4"]):
        if q["kind"] == "tbf" and q["parent"] == "root":
            f.add("qsi_gargalo_sent_bytes_total", "counter", "Bytes enviados pelo tbf do gargalo (R4 eth1)", q["sent_bytes"])
            f.add("qsi_gargalo_dropped_total", "counter", "Pacotes descartados pelo tbf do gargalo", q["dropped"])
            f.add("qsi_gargalo_backlog_packets", "gauge", "Pacotes em fila no tbf do gargalo", q["backlog_packets"])
            break

    # R2: estatísticas do classificador
    cls = ler_json(out["r2"])
    cls_ativo = 0
    if cls:
        try:
            idade = agora - time.mktime(time.strptime(cls.get("atualizado", ""), "%Y-%m-%d %H:%M:%S"))
        except ValueError:
            idade = 1e9
        cls_ativo = 1 if cls.get("estado") == "a correr" and idade < VELHO_S else 0
        for nome, c in sorted((cls.get("classes") or {}).items()):
            f.add("qsi_r2_packets_total", "counter", "Pacotes classificados pelo R2, por classe", c.get("pacotes"), classe=nome)

    # Sondas de RTT (ao vivo)
    for c in SONDAS:
        v = ler_json(out["sonda_" + c])
        if not v:
            continue
        ativa = 1 if not v.get("terminado") and agora - v.get("t_unix", 0) < VELHO_S else 0
        f.add("qsi_sonda_ativa", "gauge", "1 se a sonda de RTT está a correr", ativa, classe=c)
        f.add("qsi_sonda_enviados_total", "counter", "Pacotes enviados pela sonda", v.get("enviados"), classe=c)
        f.add("qsi_sonda_recebidos_total", "counter", "Respostas recebidas pela sonda", v.get("recebidos"), classe=c)
        if ativa:
            for q, x in sorted((v.get("janela_rtt_ms") or {}).items()):
                if q != "n":
                    f.add("qsi_sonda_rtt_ms", "gauge", "RTT da sonda no último segundo (ms)", x, classe=c, estat=q)

    f.add("qsi_vnf_ativa", "gauge", "1 se a VNF está ativa (R2: classificador a correr; R3: htb na eth1)", cls_ativo, vnf="R2-Classifier")
    f.add("qsi_vnf_ativa", "gauge", "1 se a VNF está ativa (R2: classificador a correr; R3: htb na eth1)", htb_ativo, vnf="R3-Policer")
    f.add("qsi_sessao_encontrada", "gauge", "1 se há uma sessão CORE (/tmp/pycore.*)", 1 if sess else 0)
    f.add("qsi_exporter_up", "gauge", "1 se o exporter da cadeia está a responder", 1)
    return f.texto()


# -------------------------------- CLI ---------------------------------------

def main():
    ap = argparse.ArgumentParser(description="Métricas da cadeia (R2, R3, gargalo, sondas) para o Prometheus")
    sub = ap.add_subparsers(dest="cmd")
    sp = sub.add_parser("servir")
    sp.add_argument("--porta", type=int, default=PORTA)
    sp.add_argument("--endereco", default=ENDERECO)
    sp.add_argument("--daemon", action="store_true")
    sp.add_argument("--pidfile", default=PIDFILE)
    sp.add_argument("--log", default=LOGFILE)
    sub.add_parser("uma-vez")
    sub.add_parser("estado")
    sub.add_parser("parar")
    a = ap.parse_args()

    if a.cmd == "servir":
        class H(r4._Handler):
            obter_metricas = staticmethod(recolher)
        return r4._servir_http(a, H, a.pidfile, a.log, "exporter da cadeia")
    if a.cmd == "uma-vez":
        sys.stdout.write(recolher())
        return 0
    if a.cmd == "estado":
        pid = r4._ler_pid(PIDFILE)
        if pid and r4._pid_vivo(pid):
            print("[OK]    exporter da cadeia a correr (PID %d)" % pid)
            return 0
        print("[INFO]  exporter da cadeia parado")
        return 1
    if a.cmd == "parar":
        print("[OK] exporter da cadeia parado" if r4.parar_pid(PIDFILE) else "[OK] já estava parado")
        return 0
    ap.print_help()
    return 2


if __name__ == "__main__":
    sys.exit(main())
