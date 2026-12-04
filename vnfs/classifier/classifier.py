#!/usr/bin/env python3
# =============================================================================
# classifier.py — VNF Classificação no R2-Classifier (passo 12)
#
# Dá a cada pacote um rótulo (EF, AF41 ou BE) pelo DESTINO e escreve-o no
# campo DSCP do cabeçalho IP. Corre dentro do R2: uma regra iptables (criada
# pelo classifier.sh) entrega-lhe os pacotes que vêm do R1 pela fila NFQUEUE 0;
# depois de marcados, o kernel encaminha-os para o R3.
#
#   R1 -> R2 eth0 -> iptables (mangle) -> NFQUEUE 0 -> classifier.py -> R3
#
# Motores (--motor), para comparar a sobrecarga:
#   bytes  (omissão) lê e escreve os bytes do cabeçalho diretamente
#   scapy  faz o mesmo com o Scapy (mais simples de ler, mais lento)
#
# Estatísticas: /tmp/qsi-cls/R2-Classifier.json, reescrito a cada segundo
# (pacotes por classe, remarcados, tempo no Python por pacote em µs).
#
# Requisitos na VM: sudo pip3 install NetfilterQueue scapy  (ver README)
# Uso normal: pelo classifier.sh (ativar / desativar / estado).
# =============================================================================

import argparse
import collections
import json
import os
import select
import signal
import socket
import struct
import sys
import time

# ----------------------------- Tabela de classes ----------------------------
SERVIDOR = "10.0.2.10"
CLASSES = {                    # (protocolo, porta de destino) -> rótulo
    ("udp", 5201): "EF",       # VoIP
    ("udp", 5202): "AF41",     # vídeo
    ("tcp", 5203): "BE",       # bulk
    ("udp", 5211): "EF",       # sondas de RTT (uma por classe)
    ("udp", 5212): "AF41",
    ("udp", 5213): "BE",
}
DSCP = {"EF": 46, "AF41": 34, "BE": 0}
OMISSAO = "BE"                 # tudo o resto (ping, outras portas, fragmentos)
# ----------------------------------------------------------------------------

PROTO = {6: "tcp", 17: "udp"}
DIR_ESTADO = "/tmp/qsi-cls"


def rotulo(dst, proto, dport):
    """A classificação: destino (IP, protocolo, porta) -> rótulo."""
    if dst != SERVIDOR:
        return OMISSAO
    return CLASSES.get((PROTO.get(proto), dport), OMISSAO)


def checksum_ip(cab):
    s = sum(struct.unpack("!%dH" % (len(cab) // 2), cab))
    s = (s & 0xFFFF) + (s >> 16)
    s = (s & 0xFFFF) + (s >> 16)
    return ~s & 0xFFFF


def motor_bytes(pacote):
    """Devolve (pacote novo, ou None se já estava certo; rótulo, ou None se não for IPv4)."""
    b = bytearray(pacote)
    if len(b) < 20 or b[0] >> 4 != 4:              # só IPv4
        return None, None
    ihl = (b[0] & 0x0F) * 4                        # tamanho do cabeçalho IP
    proto = b[9]
    dst = socket.inet_ntoa(bytes(b[16:20]))
    fragmento = ((b[6] & 0x1F) << 8) | b[7]        # != 0: não traz as portas
    dport = None
    if proto in PROTO and fragmento == 0 and len(b) >= ihl + 4:
        dport = (b[ihl + 2] << 8) | b[ihl + 3]     # porta de destino (UDP e TCP)
    r = rotulo(dst, proto, dport)
    tos = (DSCP[r] << 2) | (b[1] & 0x03)           # DSCP novo, ECN igual
    if tos == b[1]:
        return None, r
    b[1] = tos
    b[10:12] = b"\0\0"
    b[10:12] = struct.pack("!H", checksum_ip(bytes(b[:ihl])))
    return bytes(b), r


def motor_scapy(pacote):
    """O mesmo que motor_bytes, com o Scapy."""
    from scapy.layers.inet import IP, TCP, UDP
    p = IP(pacote)
    if p.version != 4:
        return None, None
    dport = None
    if p.frag == 0 and (TCP in p or UDP in p):
        dport = p[TCP].dport if TCP in p else p[UDP].dport
    r = rotulo(p.dst, p.proto, dport)
    tos = (DSCP[r] << 2) | (p.tos & 0x03)
    if tos == p.tos:
        return None, r
    p.tos = tos
    del p.chksum                                   # o Scapy recalcula-o
    return bytes(p), r


class Estatisticas(object):
    def __init__(self, motor):
        self.motor = motor
        self.classes = {r: {"pacotes": 0, "remarcados": 0} for r in DSCP}
        self.erros = 0
        self.tempos = collections.deque(maxlen=20000)   # µs dos últimos pacotes

    def para_dict(self, estado):
        t = sorted(self.tempos)

        def pct(q):
            return round(t[min(len(t) - 1, int(q * len(t)))], 1) if t else None

        return {"estado": estado, "motor": self.motor, "pid": os.getpid(),
                "atualizado": time.strftime("%Y-%m-%d %H:%M:%S"),
                "pacotes_total": sum(c["pacotes"] for c in self.classes.values()),
                "classes": self.classes, "erros": self.erros,
                "tempo_processamento_us": {
                    "media": round(sum(t) / len(t), 1) if t else None,
                    "p50": pct(0.50), "p95": pct(0.95), "max": round(t[-1], 1) if t else None}}


def main():
    ap = argparse.ArgumentParser(description="VNF Classificação (R2): DSCP pelo destino.")
    ap.add_argument("--motor", choices=["bytes", "scapy"], default="bytes")
    ap.add_argument("--fila", type=int, default=0)
    a = ap.parse_args()

    from netfilterqueue import NetfilterQueue
    motor = motor_bytes if a.motor == "bytes" else motor_scapy
    if a.motor == "scapy":
        import scapy.layers.inet  # noqa: F401  (se faltar, falha já e não no 1.º pacote)

    no = socket.gethostname()
    ficheiro = os.path.join(DIR_ESTADO, no + ".json")
    os.makedirs(DIR_ESTADO, exist_ok=True)
    with open(os.path.join(DIR_ESTADO, no + ".pid"), "w") as fh:
        fh.write("%d\n" % os.getpid())
    est = Estatisticas(a.motor)

    def gravar(estado):
        tmp = ficheiro + ".tmp"
        with open(tmp, "w") as fh:
            json.dump(est.para_dict(estado), fh, indent=1)
        os.replace(tmp, ficheiro)                  # quem lê nunca vê meio ficheiro

    def tratar(pkt):                               # chamada para cada pacote
        t0 = time.perf_counter()
        try:
            novo, r = motor(pkt.get_payload())
            if r is not None:
                est.classes[r]["pacotes"] += 1
                if novo is not None:
                    pkt.set_payload(novo)
                    est.classes[r]["remarcados"] += 1
        except Exception:
            est.erros += 1
        finally:
            pkt.accept()                           # um erro nunca faz perder o pacote
            est.tempos.append((time.perf_counter() - t0) * 1e6)

    parar = []
    signal.signal(signal.SIGTERM, lambda *_: parar.append(1))
    signal.signal(signal.SIGINT, lambda *_: parar.append(1))

    nfq = NetfilterQueue()
    nfq.bind(a.fila, tratar)
    gravar("a correr")
    print("ligado à fila %d (motor %s, PID %d)" % (a.fila, a.motor, os.getpid()), flush=True)
    ultimo = time.monotonic()
    try:
        while not parar:
            if select.select([nfq.get_fd()], [], [], 0.5)[0]:
                nfq.run(False)                     # trata os pacotes em espera
            if time.monotonic() - ultimo >= 1:
                gravar("a correr")
                ultimo = time.monotonic()
    finally:
        nfq.unbind()
        gravar("parado")
        print("parado", flush=True)


if __name__ == "__main__":
    sys.exit(main())
