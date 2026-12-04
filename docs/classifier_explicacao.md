# Classifier (passo 12): como funciona e porquê

## 1. A ideia

O R2 dá a cada pacote um **rótulo** (EF, AF41 ou BE) com base no **destino** e escreve-o no campo DSCP do cabeçalho IP. O R3 depois só lê esse campo.

```
R1 → R2 eth0 → iptables (mangle) → NFQUEUE 0 → classifier.py (escreve o DSCP) → kernel → R3
```

- **Uma regra iptables** no R2 entrega ao Python os pacotes que vêm do R1:
  `iptables -t mangle -I FORWARD 1 -i eth0 -j NFQUEUE --queue-num 0 --queue-bypass`
- **O `classifier.py`** recebe cada pacote, lê o IP, o protocolo e a porta de destino, escolhe o rótulo e devolve o pacote marcado.

## 2. A tabela de classes

Está no topo do `classifier.py`:

| Destino 10.0.2.10 | Rótulo | DSCP |
|---|---|---|
| udp/5201 (VoIP) | EF | 46 |
| udp/5202 (vídeo) | AF41 | 34 |
| tcp/5203 (bulk) | BE | 0 |
| udp/5211, 5212, 5213 (sondas de RTT) | EF, AF41, BE | 46, 34, 0 |
| tudo o resto (ping, outras portas) | BE | 0 |

A classificação é pelo **destino** porque é o serviço que define a classe, não quem envia (decisão de 17/11 com o professor). Cada serviço tem uma porta fixa no Servidor; a porta de origem é aleatória e não serve.

## 3. O código, parte a parte

| Parte | O que faz |
|---|---|
| `rotulo(dst, proto, dport)` | **A classificação.** Procura (protocolo, porta) na tabela; se não estiver, BE. No bónus de aprendizagem automática (F1) basta trocar esta função |
| `motor_bytes` | Lê os campos diretamente dos bytes: o comprimento do cabeçalho IP (`ihl`), o protocolo (byte 9), o IP de destino (bytes 16–19) e a porta de destino (bytes 2–3 depois do cabeçalho IP). Escreve o byte TOS como `(DSCP << 2) \| ECN`, mantendo os 2 bits de ECN, e recalcula o checksum IP |
| `motor_scapy` | Faz exatamente o mesmo com o Scapy. Serve para comparar a sobrecarga (ver secção 5) |
| `Estatisticas` | Conta pacotes e remarcações por classe e guarda o tempo que o Python gasta em cada pacote (média, p50, p95, máximo) |
| `tratar(pkt)` | Chamada para cada pacote: aplica o motor e **aceita sempre o pacote** (`finally`), por isso um erro no Python nunca faz perder tráfego |
| ciclo principal | Espera pacotes na fila e, a cada segundo, grava as estatísticas em `/tmp/qsi-cls/R2-Classifier.json`. Termina com SIGTERM |

Detalhes que convém saber explicar:
- **Só o checksum IP muda:** o checksum UDP/TCP não cobre o byte TOS.
- **Fragmentos:** só o primeiro fragmento traz as portas; os outros caem em BE. Com os tamanhos do iperf3 não há fragmentação.
- **Pacotes já marcados são corrigidos:** um cliente não se pode marcar a si próprio como EF (fronteira de confiança do DiffServ).

## 4. Os scripts

- **`classifier.sh ativar | desativar | estado [--motor scapy]`:** arranca o Python dentro do R2 (com `vcmd`), espera que ele se ligue à fila e só depois mete a regra. Ao desativar faz o contrário: tira a regra e pára o Python. Assim nunca há pacotes enviados para uma fila sem ninguém a ler.
- **`--queue-bypass`:** se o Python morrer, os pacotes passam sem marca em vez de se perderem.
- **`verificar_dscp.py`:** a prova vem do nó seguinte. `capturar` escuta no R3 e conta, por serviço, com que DSCP os pacotes chegaram; `enviar` manda pacotes já marcados com uma classe errada para ver o R2 corrigi-los.
- **`testes/T13_classifier.sh`:** corre a mesma carga em três cenários (sem classificador, motor bytes, motor scapy), verifica as marcas no R3, testa os pacotes pré-marcados e o desativar, e grava `T13/comparacao.csv`.

## 5. A comparação para o relatório

O `comparacao.csv` do T13 tem, para cada cenário com a mesma carga:

| cenário | RTT da sonda EF (p50, p95, jitter) | perdas VoIP/vídeo | débito bulk | tempo no Python por pacote |
|---|---|---|---|---|
| sem VNF | referência | | | — |
| bytes | | | | média, p95 (µs) |
| scapy | | | | média, p95 (µs) |

Daqui saem os gráficos da **sobrecarga**, que o enunciado pede: quanto custa pôr o Python no caminho dos pacotes e quanto pior fica com o Scapy. Uma medição só da marcação, num portátil, deu cerca de 0,9 µs por pacote com bytes e 83 µs com Scapy.

**Porque não usar só `iptables -j DSCP`?** Seria mais rápido, mas o Python não tocaria nos pacotes, e o professor aconselhou Python. Pode entrar no relatório como referência de desempenho.

## 6. Dependências na VM

```bash
sudo apt install build-essential python3-dev python3-pip libnetfilter-queue-dev libnfnetlink-dev
```

```bash
sudo pip3 install NetfilterQueue scapy
```

A `NetfilterQueue` liga o Python à fila do kernel (é uma extensão em C, por isso precisa do compilador). Os nós do CORE usam o Python da VM, por isso basta instalar uma vez.
