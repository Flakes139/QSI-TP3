#!/usr/bin/env python3
# =============================================================================
# verificar_dscp.py — Prova das marcas DSCP vistas no nó seguinte (passo 12)
#
# capturar: corre no R3 (eth0, a chegar do R2) e conta, por serviço (ex.
#   "udp/5201", "icmp"), quantos pacotes para o Servidor chegaram com cada
#   DSCP e ECN. Escreve JSON (lido pelo testes/util.py dscp).
#     python3 verificar_dscp.py capturar -i eth0 -t 10 --json /tmp/dscp.json
# enviar: corre num PC e envia datagramas UDP já marcados com um TOS escolhido,
#   para ver o R2 corrigir a marca (um cliente não se pode dar prioridade).
#     python3 verificar_dscp.py enviar -p 5212 --tos 0xBA -n 20
# Só biblioteca padrão; capturar precisa de root.
# =============================================================================

import argparse
import json
import socket
import sys
import time

NOMES = {0: "BE", 34: "AF41", 46: "EF"}
PROTO = {1: "icmp", 6: "tcp", 17: "udp"}


def capturar(a):
    s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(0x0800))   # só IPv4
    s.bind((a.iface, 0))
    s.settimeout(0.2)
    print("captura pronta em %s (%.0f s)" % (a.iface, a.tempo), file=sys.stderr, flush=True)
    servicos = {}
    fim = time.monotonic() + a.tempo
    while time.monotonic() < fim:
        try:
            dados, end = s.recvfrom(65535)
        except socket.timeout:
            continue
        if end[2] == socket.PACKET_OUTGOING:
            continue
        ip = dados[14:]                                   # salta o cabeçalho Ethernet
        if len(ip) < 20 or socket.inet_ntoa(ip[16:20]) != a.destino:
            continue
        ihl = (ip[0] & 0x0F) * 4
        nome = PROTO.get(ip[9], "proto%d" % ip[9])
        if ip[9] in (6, 17):
            frag = ((ip[6] & 0x1F) << 8) | ip[7]
            nome += "/frag" if frag else "/%d" % ((ip[ihl + 2] << 8) | ip[ihl + 3])
        x = servicos.setdefault(nome, {"pacotes": 0, "dscp": {}, "ecn": {}})
        x["pacotes"] += 1
        d = NOMES.get(ip[1] >> 2, str(ip[1] >> 2))
        x["dscp"][d] = x["dscp"].get(d, 0) + 1
        e = str(ip[1] & 3)
        x["ecn"][e] = x["ecn"].get(e, 0) + 1
    res = {"iface": a.iface, "destino": a.destino, "por_servico": dict(sorted(servicos.items()))}
    with open(a.json, "w") as fh:
        json.dump(res, fh, indent=1)
    for k, v in res["por_servico"].items():
        print("%-10s %7d pacotes  DSCP %s  ECN %s" % (k, v["pacotes"], v["dscp"], v["ecn"]), file=sys.stderr)
    return 0 if servicos else 1


def enviar(a):
    tos = int(a.tos, 0)
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.IPPROTO_IP, socket.IP_TOS, tos)
    for i in range(a.n):
        s.sendto(b"qsi-dscp %d" % i, (a.servidor, a.porta))
        time.sleep(0.05)
    print("enviados %d datagramas para %s udp/%d com TOS 0x%02x" % (a.n, a.servidor, a.porta, tos))
    return 0


def main():
    ap = argparse.ArgumentParser(description="Verificação das marcas DSCP (passo 12).")
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("capturar")
    p.add_argument("-i", "--iface", default="eth0")
    p.add_argument("-t", "--tempo", type=float, default=10.0)
    p.add_argument("--destino", default="10.0.2.10")
    p.add_argument("--json", required=True)
    p = sub.add_parser("enviar")
    p.add_argument("-s", "--servidor", default="10.0.2.10")
    p.add_argument("-p", "--porta", type=int, default=5212)
    p.add_argument("--tos", default="0xBA", help="byte TOS = DSCP<<2 | ECN (0xB8 = EF, 0xBA = EF + ECN 2)")
    p.add_argument("-n", type=int, default=20)
    a = ap.parse_args()
    return capturar(a) if a.cmd == "capturar" else enviar(a)


if __name__ == "__main__":
    sys.exit(main())
