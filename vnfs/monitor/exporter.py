#!/usr/bin/env python3
# =============================================================================
# exporter.py — VNF Monitorização no R4-Monitor: exporter Prometheus (passo 14)
#
# Python 3.7+, só biblioteca padrão (http.server; o prometheus_client não é
# preciso). O mesmo ficheiro tem 3 papéis:
#
# 1) EXPORTER — corre DENTRO do nó R4-Monitor (é a VNF). Serve /metrics no
#    formato de texto do Prometheus (0.0.4), com HELP e TYPE. As métricas são
#    lidas no momento de cada pedido (scrape), sem threads de fundo:
#      - contadores de interface do R4, de /proc/net/dev (é por namespace de
#        rede; o /sys/class/net de um nó do CORE pode mostrar as interfaces
#        da VM, porque o sysfs não é montado de novo no nó);
#      - `tc -s qdisc show` do R4 (todas as qdiscs menos noqueue; o tbf do
#        gargalo na eth1 também com nomes próprios qos_tbf_*);
#      - débito por classe DSCP visto no R4: contadores das regras de
#        contagem da cadeia QOS_MON (tabela mangle, ligada à FORWARD), criadas
#        pelo monitor.sh, com comentários mon-<oif>-<CLASSE>. As regras não
#        alteram os pacotes (alvo RETURN). Prova de ponta a ponta de que as
#        marcas do R2 chegam ao fim da cadeia.
#    As métricas do R3 (classes htb, police) NÃO estão aqui: o exporter corre
#    no R4 e não tem acesso ao R3; vêm do `vnfs/policer/policer.sh estado`.
#        python3 /home/core/qsi/vnfs/monitor/exporter.py servir            # primeiro plano
#        python3 /home/core/qsi/vnfs/monitor/exporter.py servir --daemon   # background (pidfile)
#        python3 /home/core/qsi/vnfs/monitor/exporter.py estado | parar
#        python3 /home/core/qsi/vnfs/monitor/exporter.py obter             # GET /metrics local
#        python3 /home/core/qsi/vnfs/monitor/exporter.py uma-vez           # métricas sem HTTP
#    Normalmente é arrancado por `vnfs/monitor/monitor.sh ativar`.
#
# 2) PROXY — corre na VM, FORA dos nós (root, precisa do vcmd). Escuta numa
#    porta da VM (omissão 9101) e, a cada GET /metrics, vai buscar as métricas
#    ao exporter do R4 com `vcmd -c <sessão>/R4-Monitor -- python3
#    exporter.py obter`, e devolve-as sem as alterar. É o caminho do
#    Prometheus (passo 14b, Docker com network_mode: host ->
#    127.0.0.1:9101) sem mexer na topologia (decisão "Acesso às métricas do
#    R4"). Arrancado por `monitor.sh ativar` no modo VM.
#        sudo python3 /home/core/qsi/vnfs/monitor/exporter.py proxy --daemon --sessao /tmp/pycore.N
#        sudo python3 /home/core/qsi/vnfs/monitor/exporter.py estado --proxy | parar --proxy
#
# 3) Funções de leitura reutilizáveis (lidas pelo coletor.py e pelos testes).
#
# Código de saída: 0 sucesso, 1 falha (porta ocupada, exporter sem resposta,
# processo parado em `estado`), 2 erro de utilização.
# =============================================================================

import argparse
import os
import re
import signal
import subprocess
import sys
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# ------------------------------- Parâmetros ---------------------------------
NO = "R4-Monitor"                 # nó onde o exporter corre (label "node")
PORTA = 9100                      # porta do exporter dentro do R4
ENDERECO = "0.0.0.0"              # todas as interfaces do R4 (o proxy usa 127.0.0.1)
PORTA_PROXY = 9101                # porta do proxy na VM (9100 fica livre para um node_exporter)
ENDERECO_PROXY = "0.0.0.0"        # na VM: o Prometheus em Docker chega com host ou bridge
CADEIA_MON = "QOS_MON"            # cadeia de contagem (mangle) criada pelo monitor.sh
COMENTARIO_RE = re.compile(r"/\* mon-([A-Za-z0-9]+)-([A-Za-z0-9]+) \*/")
IGNORAR_QDISC = {"noqueue"}       # qdiscs sem contadores úteis
DIR_TMP = "/tmp/qsi-mon"
PIDFILE = DIR_TMP + "/exporter.pid"
LOGFILE = DIR_TMP + "/exporter.log"
PIDFILE_PROXY = DIR_TMP + "/proxy.pid"
LOGFILE_PROXY = DIR_TMP + "/proxy.log"
TIMEOUT_CMD = 5.0                 # s por comando (tc, iptables)
TIMEOUT_PROXY = 8.0               # s do vcmd + obter, no proxy
VERSAO = "1"
TIPO_CONTEUDO = "text/plain; version=0.0.4; charset=utf-8"
# ----------------------------------------------------------------------------

_INICIO = time.time()
_N_SCRAPES = 0
_LOCK = threading.Lock()


# ============================ Fontes (leitura) ===============================

def _correr(cmd):
    """Corre um comando com LC_ALL=C (a VM está em pt_PT) e devolve o stdout."""
    env = dict(os.environ, LC_ALL="C")
    r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env,
                       timeout=TIMEOUT_CMD, universal_newlines=True)
    if r.returncode != 0:
        raise RuntimeError("%s: código %d: %s" % (" ".join(cmd), r.returncode, r.stderr.strip()[:200]))
    return r.stdout


def ler_proc_net_dev():
    with open("/proc/net/dev") as fh:
        return fh.read()


def ler_tc():
    return _correr(["tc", "-s", "qdisc", "show"])


def ler_iptables():
    return _correr(["iptables", "-w", "-t", "mangle", "-L", CADEIA_MON, "-v", "-x", "-n"])


# As fontes podem ser trocadas (testes locais com dados simulados)
FONTES = {"proc_net_dev": ler_proc_net_dev, "tc": ler_tc, "iptables": ler_iptables}


# ============================== Parsers ======================================

def parse_proc_net_dev(txt):
    """/proc/net/dev -> {iface: {rx_bytes, rx_packets, rx_errs, rx_drop, tx_...}}."""
    r = {}
    for linha in txt.splitlines():
        if ":" not in linha:
            continue
        nome, resto = linha.split(":", 1)
        nome = nome.strip()
        campos = resto.split()
        if not nome or len(campos) < 16 or not all(c.isdigit() for c in campos[:16]):
            continue
        v = [int(c) for c in campos[:16]]
        r[nome] = {"rx_bytes": v[0], "rx_packets": v[1], "rx_errs": v[2], "rx_drop": v[3],
                   "tx_bytes": v[8], "tx_packets": v[9], "tx_errs": v[10], "tx_drop": v[11]}
    return r


_UNID_TAXA = {"bit": 1, "kbit": 1e3, "mbit": 1e6, "gbit": 1e9, "tbit": 1e12,
              "bps": 8, "kbps": 8e3, "mbps": 8e6, "gbps": 8e9}
_UNID_TAM = {"b": 1, "kb": 1024, "mb": 1024 ** 2, "gb": 1024 ** 3}


def _taxa_bits(txt):
    m = re.match(r"^([0-9.]+)([A-Za-z]*)$", txt)
    if not m:
        return None
    return float(m.group(1)) * _UNID_TAXA.get(m.group(2).lower() or "bit", 1)


def _tamanho_bytes(txt):
    m = re.match(r"^([0-9.]+)([A-Za-z]*)$", txt)
    if not m:
        return None
    return int(float(m.group(1)) * _UNID_TAM.get(m.group(2).lower() or "b", 1))


# "pkt" nas qdiscs/classes, "pkts" nas ações (aceitar os dois)
_SENT_RE = re.compile(r"Sent (\d+) bytes (\d+) pkts? \(dropped (\d+), overlimits (\d+)(?: requeues (\d+))?\)")
_BACKLOG_RE = re.compile(r"backlog (\S+) (\d+)p")


def parse_tc_qdisc(txt):
    """`tc -s qdisc show` -> lista de qdiscs com contadores.

    Cabeçalho: 'qdisc tbf 8001: dev eth1 root refcnt 2 rate 10Mbit burst 15Kb lat 100.0ms'
    (com `show dev X` o 'dev X' não aparece; nesse caso iface = '').
    """
    res, atual = [], None
    for linha in txt.splitlines():
        if linha.startswith("qdisc "):
            p = linha.split()
            atual = {"kind": p[1], "handle": p[2], "iface": "", "parent": "",
                     "rate_bits": None, "sent_bytes": None, "sent_packets": None, "dropped": None,
                     "overlimits": None, "requeues": None, "backlog_bytes": None, "backlog_packets": None}
            for i, t in enumerate(p):
                if t == "dev" and i + 1 < len(p):
                    atual["iface"] = p[i + 1]
                elif t == "root":
                    atual["parent"] = "root"
                elif t == "parent" and i + 1 < len(p):
                    atual["parent"] = p[i + 1]
                elif t == "rate" and i + 1 < len(p) and atual["rate_bits"] is None:
                    atual["rate_bits"] = _taxa_bits(p[i + 1])
            res.append(atual)
            continue
        if atual is None:
            continue
        m = _SENT_RE.search(linha)
        if m and atual["sent_bytes"] is None:
            atual.update(sent_bytes=int(m.group(1)), sent_packets=int(m.group(2)),
                         dropped=int(m.group(3)), overlimits=int(m.group(4)),
                         requeues=int(m.group(5)) if m.group(5) is not None else None)
        m = _BACKLOG_RE.search(linha)
        if m and atual["backlog_bytes"] is None:
            atual.update(backlog_bytes=_tamanho_bytes(m.group(1)), backlog_packets=int(m.group(2)))
    return res


def parse_iptables_mon(txt):
    """`iptables -t mangle -L QOS_MON -v -x -n` -> lista de (oif, classe, pacotes, bytes)."""
    res = []
    for linha in txt.splitlines():
        p = linha.split()
        if len(p) < 2 or not p[0].isdigit() or not p[1].isdigit():
            continue
        m = COMENTARIO_RE.search(linha)
        if not m:
            continue
        res.append((m.group(1), m.group(2), int(p[0]), int(p[1])))
    return res


# ======================= Formato de texto do Prometheus ======================

def _esc(v):
    return str(v).replace("\\", "\\\\").replace("\n", "\\n").replace('"', '\\"')


def _num(v):
    if isinstance(v, float):
        if v != v:
            return "NaN"
        return repr(v)
    return str(v)


class Familias:
    """Junta as amostras por métrica e escreve HELP/TYPE uma só vez."""

    def __init__(self):
        self.ordem, self.meta, self.amostras = [], {}, {}

    def add(self, nome, tipo, ajuda, valor, **labels):
        if valor is None:
            return
        if nome not in self.meta:
            self.ordem.append(nome)
            self.meta[nome] = (tipo, ajuda)
            self.amostras[nome] = []
        self.amostras[nome].append((labels, valor))

    def texto(self):
        out = []
        for nome in self.ordem:
            tipo, ajuda = self.meta[nome]
            out.append("# HELP %s %s" % (nome, ajuda.replace("\\", "\\\\").replace("\n", "\\n")))
            out.append("# TYPE %s %s" % (nome, tipo))
            for labels, valor in self.amostras[nome]:
                if labels:
                    lab = ",".join('%s="%s"' % (k, _esc(v)) for k, v in sorted(labels.items()))
                    out.append("%s{%s} %s" % (nome, lab, _num(valor)))
                else:
                    out.append("%s %s" % (nome, _num(valor)))
        return "\n".join(out) + "\n"


def recolher(no=NO):
    """Lê todas as fontes e devolve o texto /metrics. Uma fonte que falhe não impede as outras."""
    global _N_SCRAPES
    t0 = time.time()
    f = Familias()
    estado_fontes, erros = {}, {}

    try:
        ifs = parse_proc_net_dev(FONTES["proc_net_dev"]())
        estado_fontes["proc_net_dev"] = 1
    except Exception as e:
        ifs, estado_fontes["proc_net_dev"], erros["proc_net_dev"] = {}, 0, str(e)
    for iface in sorted(ifs):
        c = ifs[iface]
        for d in ("rx", "tx"):
            f.add("qos_iface_bytes_total", "counter", "Bytes por interface do nó (/proc/net/dev, com cabeçalho Ethernet)",
                  c[d + "_bytes"], iface=iface, dir=d)
            f.add("qos_iface_packets_total", "counter", "Pacotes por interface do nó (/proc/net/dev)",
                  c[d + "_packets"], iface=iface, dir=d)
            f.add("qos_iface_errors_total", "counter", "Erros por interface do nó (/proc/net/dev)",
                  c[d + "_errs"], iface=iface, dir=d)
            f.add("qos_iface_drops_total", "counter", "Descartes por interface do nó (/proc/net/dev)",
                  c[d + "_drop"], iface=iface, dir=d)

    try:
        qds = parse_tc_qdisc(FONTES["tc"]())
        estado_fontes["tc"] = 1
    except Exception as e:
        qds, estado_fontes["tc"], erros["tc"] = [], 0, str(e)
    for q in qds:
        if q["kind"] in IGNORAR_QDISC:
            continue
        lab = dict(iface=q["iface"], kind=q["kind"], handle=q["handle"], parent=q["parent"])
        f.add("qos_qdisc_sent_bytes_total", "counter", "Bytes enviados pela qdisc (tc -s qdisc)", q["sent_bytes"], **lab)
        f.add("qos_qdisc_sent_packets_total", "counter", "Pacotes enviados pela qdisc (tc -s qdisc)", q["sent_packets"], **lab)
        f.add("qos_qdisc_dropped_total", "counter", "Pacotes descartados pela qdisc (tc -s qdisc)", q["dropped"], **lab)
        f.add("qos_qdisc_overlimits_total", "counter", "Overlimits da qdisc (tc -s qdisc)", q["overlimits"], **lab)
        f.add("qos_qdisc_requeues_total", "counter", "Requeues da qdisc (tc -s qdisc)", q["requeues"], **lab)
        f.add("qos_qdisc_backlog_bytes", "gauge", "Bytes em fila na qdisc (tc -s qdisc)", q["backlog_bytes"], **lab)
        f.add("qos_qdisc_backlog_packets", "gauge", "Pacotes em fila na qdisc (tc -s qdisc)", q["backlog_packets"], **lab)
    for q in qds:
        if q["kind"] != "tbf" or q["parent"] != "root":
            continue
        lab = dict(iface=q["iface"])
        f.add("qos_tbf_sent_bytes_total", "counter", "Bytes enviados pelo tbf do gargalo (raiz)", q["sent_bytes"], **lab)
        f.add("qos_tbf_sent_packets_total", "counter", "Pacotes enviados pelo tbf do gargalo", q["sent_packets"], **lab)
        f.add("qos_tbf_dropped_total", "counter", "Pacotes descartados pelo tbf do gargalo", q["dropped"], **lab)
        f.add("qos_tbf_overlimits_total", "counter", "Overlimits do tbf do gargalo", q["overlimits"], **lab)
        f.add("qos_tbf_backlog_bytes", "gauge", "Bytes em fila no tbf do gargalo", q["backlog_bytes"], **lab)
        f.add("qos_tbf_backlog_packets", "gauge", "Pacotes em fila no tbf do gargalo", q["backlog_packets"], **lab)
        f.add("qos_tbf_rate_bits_per_second", "gauge", "Taxa configurada do tbf do gargalo", q["rate_bits"], **lab)

    try:
        regras = parse_iptables_mon(FONTES["iptables"]())
        estado_fontes["iptables"] = 1
    except Exception as e:
        regras, estado_fontes["iptables"], erros["iptables"] = [], 0, str(e)
    for oif, classe, pk, by in regras:
        f.add("qos_class_bytes_total", "counter",
              "Bytes IP por classe DSCP encaminhados pelo nó, por interface de saída (regras de contagem QOS_MON)",
              by, **{"class": classe, "oif": oif})
        f.add("qos_class_packets_total", "counter",
              "Pacotes por classe DSCP encaminhados pelo nó, por interface de saída (regras de contagem QOS_MON)",
              pk, **{"class": classe, "oif": oif})
    f.add("qos_class_rules", "gauge", "Regras de contagem encontradas na cadeia QOS_MON", len(regras))

    with _LOCK:
        _N_SCRAPES += 1
        n = _N_SCRAPES
    for s in ("proc_net_dev", "tc", "iptables"):
        f.add("qos_exporter_source_up", "gauge", "1 se a fonte foi lida sem erro", estado_fontes[s], source=s)
    f.add("qos_exporter_info", "gauge", "Informação do exporter", 1, node=no, version=VERSAO)
    f.add("qos_exporter_start_time_seconds", "gauge", "Hora de arranque do exporter (epoch)", round(_INICIO, 3))
    f.add("qos_exporter_scrapes_total", "counter", "Pedidos de métricas servidos", n)
    f.add("qos_exporter_scrape_duration_seconds", "gauge", "Tempo da recolha deste pedido", round(time.time() - t0, 6))
    f.add("qos_exporter_up", "gauge", "1 se o exporter está a responder", 1)
    txt = f.texto()
    for s, e in sorted(erros.items()):
        txt += "# erro na fonte %s: %s\n" % (s, e.replace("\n", " "))
    return txt


# ================================ HTTP ========================================

class _Handler(BaseHTTPRequestHandler):
    server_version = "qsi-monitor/" + VERSAO
    obter_metricas = staticmethod(lambda: recolher())

    def _responder(self, codigo, corpo, tipo=TIPO_CONTEUDO):
        dados = corpo.encode("utf-8")
        self.send_response(codigo)
        self.send_header("Content-Type", tipo)
        self.send_header("Content-Length", str(len(dados)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(dados)

    def do_GET(self):
        caminho = self.path.split("?", 1)[0]
        if caminho == "/metrics":
            try:
                corpo = type(self).obter_metricas()
            except Exception as e:
                self._responder(503, "# erro: %s\n" % e)
                return
            self._responder(200, corpo)
        elif caminho == "/":
            self._responder(200, "QoS monitor (%s). Métricas em /metrics\n" % NO, "text/plain; charset=utf-8")
        else:
            self._responder(404, "não existe: %s\n" % caminho, "text/plain; charset=utf-8")

    do_HEAD = do_GET

    def log_message(self, fmt, *args):   # sem uma linha por pedido no log
        pass


# =========================== Processo / pidfile ==============================

def _pid_vivo(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def _ler_pid(pidfile):
    try:
        with open(pidfile) as fh:
            return int(fh.read().strip())
    except (OSError, ValueError):
        return None


def parar_pid(pidfile):
    """Pára o processo do pidfile (SIGTERM, depois SIGKILL). True se havia um a correr."""
    pid = _ler_pid(pidfile)
    if pid is None or not _pid_vivo(pid):
        try:
            os.remove(pidfile)
        except OSError:
            pass
        return False
    os.kill(pid, signal.SIGTERM)
    for _ in range(30):
        if not _pid_vivo(pid):
            break
        time.sleep(0.1)
    else:
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    try:
        os.remove(pidfile)
    except OSError:
        pass
    return True


def _daemonizar(logfile):
    """Fork duplo; stdin/stdout/stderr fechados (o vcmd não fica à espera)."""
    if os.fork() > 0:
        os._exit(0)
    os.setsid()
    if os.fork() > 0:
        os._exit(0)
    os.chdir("/")
    sys.stdout.flush()
    sys.stderr.flush()
    nul = os.open(os.devnull, os.O_RDWR)
    log = os.open(logfile, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o644)
    os.dup2(nul, 0)
    os.dup2(log, 1)
    os.dup2(log, 2)
    os.close(nul)
    os.close(log)


def _log(msg):
    print("%s %s" % (time.strftime("%Y-%m-%d %H:%M:%S"), msg), file=sys.stderr, flush=True)


def _servir_http(args, handler, pidfile, logfile, descricao):
    if args.daemon:
        if not hasattr(os, "fork"):
            print("--daemon só funciona em Linux; correr sem --daemon.", file=sys.stderr)
            return 2
        os.makedirs(os.path.dirname(pidfile) or ".", exist_ok=True)
        os.makedirs(os.path.dirname(logfile) or ".", exist_ok=True)
        if parar_pid(pidfile):
            print("%s anterior parado (idempotente)" % descricao, file=sys.stderr)
    # abrir a porta antes de daemonizar, para o erro (porta ocupada) aparecer no terminal
    try:
        srv = ThreadingHTTPServer((args.endereco, args.porta), handler)
    except OSError as e:
        print("[FALHA] não foi possível escutar em %s:%d: %s" % (args.endereco, args.porta, e), file=sys.stderr)
        return 1
    srv.daemon_threads = True
    if args.daemon:
        _daemonizar(logfile)
        with open(pidfile, "w") as fh:
            fh.write("%d\n" % os.getpid())

    def _terminar(signum, frame):
        threading.Thread(target=srv.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, _terminar)
    signal.signal(signal.SIGINT, _terminar)
    _log("%s em http://%s:%d/metrics (PID %d)" % (descricao, args.endereco, args.porta, os.getpid()))
    if not args.daemon:
        print("%s em http://%s:%d/metrics (Ctrl+C para parar)" % (descricao, args.endereco, args.porta),
              file=sys.stderr, flush=True)
    try:
        srv.serve_forever(poll_interval=0.5)
    finally:
        srv.server_close()
        _log("%s a terminar" % descricao)
        if args.daemon and _ler_pid(pidfile) == os.getpid():
            try:
                os.remove(pidfile)
            except OSError:
                pass
    return 0


# ============================== Subcomandos ==================================

def cmd_servir(args):
    no = args.no

    class H(_Handler):
        obter_metricas = staticmethod(lambda: recolher(no))

    return _servir_http(args, H, args.pidfile, args.log, "exporter do %s" % no)


def obter_url(url, timeout=5.0):
    with urllib.request.urlopen(url, timeout=timeout) as r:
        if r.status != 200:
            raise RuntimeError("HTTP %d" % r.status)
        return r.read().decode("utf-8")


def cmd_obter(args):
    url = args.url or "http://127.0.0.1:%d/metrics" % args.porta
    try:
        sys.stdout.write(obter_url(url, args.timeout))
    except Exception as e:
        print("[FALHA] sem resposta de %s: %s" % (url, e), file=sys.stderr)
        return 1
    return 0


def cmd_uma_vez(args):
    sys.stdout.write(recolher(args.no))
    return 0


def obter_vcmd(sessao, no, porta, timeout=TIMEOUT_PROXY):
    """Vai buscar /metrics ao exporter de um nó do CORE, via vcmd (usado pelo proxy e pelo coletor)."""
    cmd = ["vcmd", "-c", os.path.join(sessao, no), "--", "env", "LC_ALL=C", "python3",
           os.path.abspath(__file__), "obter", "--porta", str(porta)]
    r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL,
                       timeout=timeout, universal_newlines=True)
    if r.returncode != 0 or "qos_exporter_up" not in r.stdout:
        raise RuntimeError("vcmd %s: código %d: %s" % (no, r.returncode, r.stderr.strip()[:200]))
    return r.stdout


def cmd_proxy(args):
    if not args.sessao:
        print("Falta --sessao /tmp/pycore.N", file=sys.stderr)
        return 2
    sessao, no, porta = args.sessao, args.no, args.porta_exporter

    class H(_Handler):
        obter_metricas = staticmethod(lambda: obter_vcmd(sessao, no, porta))

    return _servir_http(args, H, args.pidfile, args.log, "proxy do exporter do %s (%s)" % (no, sessao))


def cmd_estado(args):
    pidfile = args.pidfile or (PIDFILE_PROXY if args.proxy else PIDFILE)
    nome = "proxy" if args.proxy else "exporter"
    pid = _ler_pid(pidfile)
    if pid is not None and _pid_vivo(pid):
        print("[OK]    %s a correr (PID %d, %s)" % (nome, pid, pidfile))
        return 0
    print("[INFO]  %s parado (sem processo vivo em %s)" % (nome, pidfile))
    return 1


def cmd_parar(args):
    pidfile = args.pidfile or (PIDFILE_PROXY if args.proxy else PIDFILE)
    nome = "proxy" if args.proxy else "exporter"
    if parar_pid(pidfile):
        print("[OK] %s parado" % nome)
    else:
        print("[OK] %s já estava parado" % nome)
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description="Exporter Prometheus da VNF Monitorização (R4), passo 14")
    sub = ap.add_subparsers(dest="cmd")

    sp = sub.add_parser("servir", help="exporter HTTP /metrics (dentro do R4)")
    sp.add_argument("--porta", type=int, default=PORTA, help="omissão: %(default)s")
    sp.add_argument("--endereco", default=ENDERECO, help="omissão: %(default)s")
    sp.add_argument("--no", default=NO, help="label node (omissão: %(default)s)")
    sp.add_argument("--daemon", action="store_true", help="background (idempotente, pidfile)")
    sp.add_argument("--pidfile", default=PIDFILE, help="omissão: %(default)s")
    sp.add_argument("--log", default=LOGFILE, help="omissão: %(default)s")

    sp = sub.add_parser("proxy", help="proxy na VM: /metrics do R4 via vcmd")
    sp.add_argument("--sessao", help="sessão CORE, ex.: /tmp/pycore.1")
    sp.add_argument("--no", default=NO, help="omissão: %(default)s")
    sp.add_argument("--porta", type=int, default=PORTA_PROXY, help="porta na VM (omissão: %(default)s)")
    sp.add_argument("--endereco", default=ENDERECO_PROXY, help="omissão: %(default)s")
    sp.add_argument("--porta-exporter", type=int, default=PORTA, help="porta do exporter no nó (omissão: %(default)s)")
    sp.add_argument("--daemon", action="store_true", help="background (idempotente, pidfile)")
    sp.add_argument("--pidfile", default=PIDFILE_PROXY, help="omissão: %(default)s")
    sp.add_argument("--log", default=LOGFILE_PROXY, help="omissão: %(default)s")

    sp = sub.add_parser("obter", help="GET /metrics e escreve no stdout")
    sp.add_argument("--porta", type=int, default=PORTA, help="omissão: %(default)s")
    sp.add_argument("--url", help="URL completo (omissão: http://127.0.0.1:PORTA/metrics)")
    sp.add_argument("--timeout", type=float, default=5.0)

    sp = sub.add_parser("uma-vez", help="recolhe e escreve as métricas, sem HTTP")
    sp.add_argument("--no", default=NO)

    for nome in ("estado", "parar"):
        sp = sub.add_parser(nome, help="%s do exporter (ou do proxy, com --proxy)" % nome)
        sp.add_argument("--proxy", action="store_true", help="o proxy da VM em vez do exporter")
        sp.add_argument("--pidfile", help="omissão: %s ou %s" % (PIDFILE, PIDFILE_PROXY))

    args = ap.parse_args(argv)
    f = {"servir": cmd_servir, "proxy": cmd_proxy, "obter": cmd_obter, "uma-vez": cmd_uma_vez,
         "estado": cmd_estado, "parar": cmd_parar}.get(args.cmd)
    if f is None:
        ap.print_help()
        return 2
    return f(args)


if __name__ == "__main__":
    sys.exit(main())
