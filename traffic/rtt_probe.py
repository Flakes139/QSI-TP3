#!/usr/bin/env python3
# =============================================================================
# rtt_probe.py — Sonda de RTT por classe (eco UDP), passo 5a
#
# O mesmo ficheiro faz de servidor e de cliente (Python 3.7+, só biblioteca
# padrão). O ping é ICMP e o R2 marca-o como BE, por isso não mede a latência
# do VoIP; esta sonda usa portas UDP próprias que o R2 classifica como as
# classes que representam (decisão "Medição de latência por classe"):
#     5211/udp -> EF     5212/udp -> AF41     5213/udp -> BE
# A sonda não mexe no TOS/DSCP: a marca é feita pelo R2 pela porta de destino.
#
# SERVIDOR — corre no nó **Servidor** (10.0.2.10). Eco UDP nas 3 portas (um
# único processo com `selectors`): devolve cada pacote tal como veio.
# Normalmente é arrancado por `traffic/servidor.sh` (que também arranca os
# iperf3), mas pode correr sozinho no terminal do nó Servidor:
#     python3 /home/core/qsi/traffic/rtt_probe.py servidor            # em primeiro plano
#     python3 /home/core/qsi/traffic/rtt_probe.py servidor --daemon   # em background
#     python3 /home/core/qsi/traffic/rtt_probe.py servidor --estado
#     python3 /home/core/qsi/traffic/rtt_probe.py servidor --parar
# Com --daemon é idempotente: se já houver um eco (pidfile em PIDFILE), é
# parado e arrancado de novo.
#
# CLIENTE — corre nos PCs (PC-VoIP -> EF, PC-Video -> AF41, PC-Bulk -> BE).
# Envia pacotes com número de sequência e timestamp `time.monotonic_ns()` à
# taxa e tamanho dados, durante N s, e mede o RTT de cada um na própria
# máquina (sem relógios sincronizados). Perdido = sem resposta até --timeout.
# Deteta duplicados e respostas fora de ordem. Normalmente é lançado pelo
# `traffic/run.sh` (uma sonda por classe ao mesmo tempo que o tráfego), mas
# corre à mão no terminal de um PC:
#     python3 /home/core/qsi/traffic/rtt_probe.py cliente --classe ef -t 10
#     python3 /home/core/qsi/traffic/rtt_probe.py cliente --classe be -t 30 \
#         --csv /home/core/qsi/experiments/rtt_be.csv --json /home/core/qsi/experiments/rtt_be.json
# Saída: CSV por pacote (seq, t_envio_s, t_envio_unix, rtt_ms; rtt_ms vazio
# se perdido) e resumo JSON (enviados, recebidos, perda %, RTT min/média/
# p50/p95/p99/max e jitter = média de |RTT_i - RTT_{i-1}| entre pacotes
# recebidos consecutivos, no estilo da RFC 3550). Sem --json, o resumo JSON
# vai para o stdout. Uma linha de resumo legível vai sempre para o stderr.
#
# Ao vivo (passo 14b): com --vivo FICHEIRO, o cliente reescreve FICHEIRO a
# cada segundo (JSON: enviados e recebidos acumulados e RTT p50/p95/max dos
# pacotes recebidos no último segundo). É lido pelo monitoring/exporter_cadeia.py
# para o Grafana. O run.sh passa --vivo /tmp/qsi-rtt/vivo_<classe>.json.
#
# Ajuda: python3 rtt_probe.py -h | servidor -h | cliente -h
# Código de saída do cliente: 0 se recebeu pelo menos uma resposta, 1 se não
# recebeu nenhuma (eco parado, firewall, rota), 2 em erro de utilização.
# =============================================================================

import argparse
import json
import os
import selectors
import signal
import socket
import struct
import sys
import time

# ------------------------------- Parâmetros ---------------------------------
SERVER_IP = "10.0.2.10"
CLASSES = {"ef": 5211, "af41": 5212, "be": 5213}    # classe -> porta UDP no Servidor
PORTAS_ECO = [5211, 5212, 5213]
BIND_IP = "0.0.0.0"
TAXA = 20.0                       # pacotes/s
TAMANHO = 64                      # bytes de payload UDP por pacote
DURACAO = 30.0                    # s de envio
TIMEOUT = 1.0                     # s sem resposta -> pacote perdido
PIDFILE = "/tmp/qsi-rtt/eco.pid"
LOGFILE = "/tmp/qsi-rtt/eco.log"
MAGIC = b"QRTT"
HDR = struct.Struct("!4sIQ")      # magic, seq (uint32), t_envio monotonic_ns (uint64)
# ----------------------------------------------------------------------------

_parar = False


def _sinal(signum, frame):
    global _parar
    _parar = True


def _log(msg, fh=None):
    linha = "%s %s" % (time.strftime("%Y-%m-%d %H:%M:%S"), msg)
    print(linha, file=fh or sys.stderr, flush=True)


# =============================== Servidor ===================================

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


def servidor_parar(pidfile):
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
    """Fork duplo; fecha stdin/stdout/stderr (para o vcmd e o `| tee` do run.sh não ficarem à espera)."""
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


def servidor(args):
    portas = [int(p) for p in args.portas.split(",") if p.strip()]
    pidfile = args.pidfile

    if args.estado:
        pid = _ler_pid(pidfile)
        if pid is not None and _pid_vivo(pid):
            print("[OK]    eco UDP a correr (PID %d) nas portas %s" % (pid, ",".join(map(str, portas))))
            return 0
        print("[FALHA] eco UDP parado (sem processo vivo em %s)" % pidfile)
        return 1

    if args.parar:
        if servidor_parar(pidfile):
            print("[OK] eco UDP parado")
        else:
            print("[OK] eco UDP já estava parado")
        return 0

    if args.daemon:
        if not hasattr(os, "fork"):
            print("--daemon só funciona em Linux; correr sem --daemon.", file=sys.stderr)
            return 2
        os.makedirs(os.path.dirname(pidfile) or ".", exist_ok=True)
        os.makedirs(os.path.dirname(args.log) or ".", exist_ok=True)
        if servidor_parar(pidfile):
            print("eco UDP anterior parado (idempotente)", file=sys.stderr)

    # abrir os sockets antes de daemonizar, para os erros (porta ocupada) aparecerem no terminal
    sel = selectors.DefaultSelector()
    socks = []
    try:
        for p in portas:
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.bind((args.bind, p))
            s.setblocking(False)
            sel.register(s, selectors.EVENT_READ, p)
            socks.append(s)
    except OSError as e:
        print("[FALHA] não foi possível abrir %s:%s/udp: %s" % (args.bind, p, e), file=sys.stderr)
        print("        (há outro eco a correr? pkill -f 'rtt_probe.py servidor')", file=sys.stderr)
        return 1

    if args.daemon:
        _daemonizar(args.log)
        with open(pidfile, "w") as fh:
            fh.write("%d\n" % os.getpid())
    signal.signal(signal.SIGTERM, _sinal)
    signal.signal(signal.SIGINT, _sinal)

    cont = {p: 0 for p in portas}
    _log("eco UDP em %s portas %s (PID %d)" % (args.bind, ",".join(map(str, portas)), os.getpid()))
    if not args.daemon:
        print("eco UDP à escuta em %s:%s/udp (Ctrl+C para parar)"
              % (args.bind, ",".join(map(str, portas))), file=sys.stderr, flush=True)
    while not _parar:
        try:
            eventos = sel.select(timeout=0.5)
        except InterruptedError:
            continue
        for chave, _ in eventos:
            s = chave.fileobj
            while True:
                try:
                    dados, origem = s.recvfrom(65535)
                except (BlockingIOError, InterruptedError):
                    break
                except OSError:
                    break        # ex.: ICMP port unreachable de um cliente que já saiu
                try:
                    s.sendto(dados, origem)
                except OSError:
                    pass
                cont[chave.data] += 1
    _log("eco UDP a terminar; pacotes devolvidos por porta: %s" % cont)
    for s in socks:
        s.close()
    if args.daemon and _ler_pid(pidfile) == os.getpid():
        try:
            os.remove(pidfile)
        except OSError:
            pass
    return 0


# ================================ Cliente ===================================

def percentil(ordenados, q):
    """Percentil com interpolação linear (como o numpy por omissão); `ordenados` já ordenado."""
    if not ordenados:
        return None
    if len(ordenados) == 1:
        return ordenados[0]
    pos = (len(ordenados) - 1) * q / 100.0
    i = int(pos)
    f = pos - i
    if i + 1 >= len(ordenados):
        return ordenados[-1]
    return ordenados[i] + (ordenados[i + 1] - ordenados[i]) * f


def _r(x, n=3):
    return None if x is None else round(x, n)


def _escrever_vivo(caminho, classe, enviados, recebidos, janela_ms, terminado):
    """Estado ao vivo da sonda (escrita atómica: o leitor nunca vê meio ficheiro)."""
    ordenados = sorted(janela_ms)
    dados = {"classe": classe, "t_unix": round(time.time(), 3), "enviados": enviados,
             "recebidos": recebidos, "terminado": terminado,
             "janela_rtt_ms": {"n": len(ordenados), "p50": _r(percentil(ordenados, 50)),
                               "p95": _r(percentil(ordenados, 95)),
                               "max": _r(ordenados[-1] if ordenados else None)}}
    try:
        os.makedirs(os.path.dirname(os.path.abspath(caminho)), exist_ok=True)
        tmp = caminho + ".tmp"
        with open(tmp, "w") as fh:
            json.dump(dados, fh)
        os.replace(tmp, caminho)
    except OSError:
        pass   # o estado ao vivo é só para o painel: nunca faz falhar a medição


def cliente(args):
    if args.porta is None:
        porta = CLASSES[args.classe]
    else:
        porta = args.porta
    classe = args.classe if args.porta is None else (args.classe or "porta%d" % porta)
    if args.taxa <= 0 or args.duracao <= 0 or args.timeout <= 0:
        print("taxa, duração e timeout têm de ser > 0", file=sys.stderr)
        return 2
    if args.tamanho < HDR.size:
        print("tamanho mínimo: %d B" % HDR.size, file=sys.stderr)
        return 2

    signal.signal(signal.SIGTERM, _sinal)
    signal.signal(signal.SIGINT, _sinal)

    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)   # TOS não é alterado
    s.connect((args.servidor, porta))
    s.setblocking(False)
    sel = selectors.DefaultSelector()
    sel.register(s, selectors.EVENT_READ)

    n_total = max(1, int(round(args.taxa * args.duracao)))
    intervalo_ns = int(1e9 / args.taxa)
    timeout_ns = int(args.timeout * 1e9)
    enchimento = b"\x00" * (args.tamanho - HDR.size)

    t_envio = {}        # seq -> monotonic_ns do envio
    t_unix = {}         # seq -> time.time() do envio (para cruzar com outras medições)
    rtt = {}            # seq -> RTT em ns (só respostas dentro do timeout)
    duplicados = 0
    fora_ordem = 0
    tardios = 0         # respostas que chegaram depois do timeout (contam como perdidas)
    invalidos = 0
    recusados = 0       # ICMP port unreachable (eco parado no Servidor)
    max_seq_rx = -1
    janela_ms = []      # RTTs recebidos desde a última escrita do --vivo
    prox_vivo = 0

    print("[sonda %s] %s -> %s:%d/udp, %.0f pkt/s, %d B, %.1f s, timeout %.1f s"
          % (classe, socket.gethostname(), args.servidor, porta, args.taxa, args.tamanho,
             args.duracao, args.timeout), file=sys.stderr, flush=True)

    t0 = time.monotonic_ns()
    t0_unix = time.time()
    seq = 0
    prox = t0
    fim_espera = None
    while True:
        agora = time.monotonic_ns()
        if args.vivo and agora >= prox_vivo:
            _escrever_vivo(args.vivo, classe, seq, len(rtt), janela_ms, False)
            janela_ms = []
            prox_vivo = agora + 1_000_000_000
        if _parar and fim_espera is None:
            n_total = seq                       # interrompido: não envia mais, espera as respostas
            fim_espera = agora + timeout_ns
        if seq < n_total and agora >= prox:
            ts = time.monotonic_ns()
            try:
                s.send(HDR.pack(MAGIC, seq, ts) + enchimento)
            except (ConnectionRefusedError, ConnectionResetError):
                recusados += 1
            except OSError:
                recusados += 1
            t_envio[seq] = ts
            t_unix[seq] = t0_unix + (ts - t0) / 1e9
            seq += 1
            # se o processo atrasou mais do que um intervalo, não manda rajadas para recuperar
            prox = max(prox + intervalo_ns, ts - intervalo_ns)
            if seq >= n_total:
                fim_espera = ts + timeout_ns
            continue
        limite = prox if seq < n_total else fim_espera
        if seq >= n_total and agora >= fim_espera:
            break
        espera = max(0.0, (limite - agora) / 1e9)
        for _ in sel.select(timeout=min(espera, 0.2)):
            while True:
                try:
                    dados = s.recv(65535)
                except (BlockingIOError, InterruptedError):
                    break
                except (ConnectionRefusedError, ConnectionResetError):
                    recusados += 1
                    break
                except OSError:
                    break
                t_rx = time.monotonic_ns()
                if len(dados) < HDR.size:
                    invalidos += 1
                    continue
                magic, sq, ts = HDR.unpack_from(dados)
                if magic != MAGIC or t_envio.get(sq) != ts:
                    invalidos += 1
                    continue
                if sq in rtt:
                    duplicados += 1
                    continue
                d = t_rx - ts
                if d > timeout_ns:
                    tardios += 1
                    continue
                rtt[sq] = d
                janela_ms.append(d / 1e6)
                if sq < max_seq_rx:
                    fora_ordem += 1
                else:
                    max_seq_rx = sq
    s.close()
    if args.vivo:
        _escrever_vivo(args.vivo, classe, seq, len(rtt), janela_ms, True)

    enviados = seq
    recebidos = len(rtt)
    rtts_ms = [rtt[k] / 1e6 for k in sorted(rtt)]          # por ordem de sequência
    ordenados = sorted(rtts_ms)
    if len(rtts_ms) >= 2:
        jitter = sum(abs(b - a) for a, b in zip(rtts_ms, rtts_ms[1:])) / (len(rtts_ms) - 1)
    else:
        jitter = None
    perda = 100.0 * (enviados - recebidos) / enviados if enviados else None
    resumo = {
        "classe": classe,
        "origem": socket.gethostname(),
        "servidor": args.servidor,
        "porta": porta,
        "taxa_pps": args.taxa,
        "tamanho_bytes": args.tamanho,
        "duracao_s": args.duracao,
        "timeout_s": args.timeout,
        "inicio_unix": round(t0_unix, 6),
        "interrompido": _parar,
        "enviados": enviados,
        "recebidos": recebidos,
        "perdidos": enviados - recebidos,
        "perda_pct": _r(perda),
        "tardios": tardios,
        "duplicados": duplicados,
        "fora_de_ordem": fora_ordem,
        "invalidos": invalidos,
        "recusados_icmp": recusados,
        "rtt_ms": {
            "min": _r(ordenados[0] if ordenados else None),
            "media": _r(sum(ordenados) / len(ordenados) if ordenados else None),
            "p50": _r(percentil(ordenados, 50)),
            "p95": _r(percentil(ordenados, 95)),
            "p99": _r(percentil(ordenados, 99)),
            "max": _r(ordenados[-1] if ordenados else None),
        },
        "jitter_ms": _r(jitter),
    }

    if args.csv:
        os.makedirs(os.path.dirname(os.path.abspath(args.csv)), exist_ok=True)
        with open(args.csv, "w", newline="\n") as fh:
            fh.write("seq,t_envio_s,t_envio_unix,rtt_ms\n")
            for k in range(enviados):
                r = rtt.get(k)
                fh.write("%d,%.6f,%.6f,%s\n" % (k, (t_envio[k] - t0) / 1e9, t_unix[k],
                                                "" if r is None else "%.3f" % (r / 1e6)))
    texto = json.dumps(resumo, indent=2, ensure_ascii=False)
    if args.json:
        os.makedirs(os.path.dirname(os.path.abspath(args.json)), exist_ok=True)
        with open(args.json, "w", newline="\n") as fh:
            fh.write(texto + "\n")
    else:
        print(texto)

    r = resumo["rtt_ms"]
    fmt = lambda x: "-" if x is None else "%.3f" % x
    print("[sonda %s] enviados %d, recebidos %d, perda %s %%, RTT p50 %s p95 %s p99 %s max %s ms, "
          "jitter %s ms, duplicados %d, fora de ordem %d, tardios %d%s"
          % (classe, enviados, recebidos, fmt(perda), fmt(r["p50"]), fmt(r["p95"]), fmt(r["p99"]),
             fmt(r["max"]), fmt(jitter), duplicados, fora_ordem, tardios,
             ", recusados (ICMP) %d" % recusados if recusados else ""), file=sys.stderr)
    return 0 if recebidos > 0 else 1


# ================================== CLI =====================================

def main(argv=None):
    ap = argparse.ArgumentParser(
        description="Sonda de RTT por classe (eco UDP). Servidor no nó Servidor; cliente nos PCs.",
        epilog="Portas por classe: " + ", ".join("%s=%d/udp" % kv for kv in CLASSES.items()))
    sub = ap.add_subparsers(dest="modo")

    sp = sub.add_parser("servidor", help="eco UDP nas portas das sondas (nó Servidor)")
    sp.add_argument("--portas", default=",".join(map(str, PORTAS_ECO)),
                    help="portas UDP separadas por vírgulas (omissão: %(default)s)")
    sp.add_argument("--bind", default=BIND_IP, help="IP local (omissão: %(default)s)")
    sp.add_argument("--daemon", action="store_true", help="correr em background (idempotente, pidfile)")
    sp.add_argument("--estado", action="store_true", help="mostrar se o eco está a correr e sair")
    sp.add_argument("--parar", action="store_true", help="parar o eco em background e sair")
    sp.add_argument("--pidfile", default=PIDFILE, help="omissão: %(default)s")
    sp.add_argument("--log", default=LOGFILE, help="log do modo --daemon (omissão: %(default)s)")

    cp = sub.add_parser("cliente", help="envia pacotes e mede RTT, jitter e perda (PCs)")
    cp.add_argument("--classe", choices=sorted(CLASSES), default=None,
                    help="classe a medir; define a porta (ef=5211, af41=5212, be=5213)")
    cp.add_argument("-p", "--porta", type=int, default=None, help="porta UDP (em vez de --classe)")
    cp.add_argument("-s", "--servidor", default=SERVER_IP, help="IP do Servidor (omissão: %(default)s)")
    cp.add_argument("-r", "--taxa", type=float, default=TAXA, help="pacotes/s (omissão: %(default)s)")
    cp.add_argument("-l", "--tamanho", type=int, default=TAMANHO,
                    help="bytes de payload UDP (omissão: %(default)s, mínimo " + str(HDR.size) + ")")
    cp.add_argument("-t", "--duracao", type=float, default=DURACAO, help="s de envio (omissão: %(default)s)")
    cp.add_argument("--timeout", type=float, default=TIMEOUT,
                    help="s sem resposta para dar o pacote como perdido (omissão: %(default)s)")
    cp.add_argument("--csv", default=None, help="ficheiro CSV por pacote")
    cp.add_argument("--json", default=None, help="ficheiro do resumo JSON (sem isto: stdout)")
    cp.add_argument("--vivo", default=None,
                    help="ficheiro JSON reescrito a cada segundo com o estado ao vivo (painel do passo 14b)")

    args = ap.parse_args(argv)
    if args.modo == "servidor":
        return servidor(args)
    if args.modo == "cliente":
        if args.classe is None and args.porta is None:
            cp.error("indicar --classe ou --porta")
        return cliente(args)
    ap.print_help()
    return 2


if __name__ == "__main__":
    sys.exit(main())
