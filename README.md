# QSI-TP3 — Implementação de mecanismos de QoS usando VNFs

Trabalho Prático 3 da UC **Qualidade de Serviço na Internet** (Universidade do Minho, 2026/2027).

O objetivo é construir uma cadeia de **VNFs** (funções de rede virtualizadas) que aplica QoS a tráfego
multimédia e best-effort numa rede emulada, e medir o impacto em latência, jitter, throughput e perda.

O progresso detalhado, passo a passo, está em **[ESTADO.md](ESTADO.md)**.

## Ambiente



- **Emulador:** [CORE](https://github.com/coreemu/core), numa VM Linux. Cada nó do CORE é um namespace Linux, por isso cada VNF é uma função de rede em software, sem hardware físico.
- **Versão do CORE:** _por registar_
- **Ferramentas previstas:** iperf3 (tráfego), iptables/nftables (controlo de acesso), iptables mangle/Scapy (classificação DSCP), `tc` (policiamento e escalonamento), Prometheus/Grafana (monitorização).

## Topologia

Ficheiros: [`tp3_topologia.imn`](tp3_topologia.imn) (formato legado do CORE) e [`tp3_topologia.xml`](tp3_topologia.xml) (CORE ≥ 7). Os dois descrevem a mesma rede e devem ser mantidos iguais.

```
PC-VoIP    10.0.1.10 ─┐
PC-Video   10.0.1.11 ─┤
PC-Bulk    10.0.1.12 ─┼─ SW1 ─ R1-Firewall ─ R2-Classifier ─ R3-Policer ─ R4-Monitor ══ SW2 ─ Servidor
PC-Intruso 10.0.1.13 ─┘        10.0.1.1     10.0.12.0/24    10.0.23.0/24  10.0.34.0/24 ║      10.0.2.10
                                                                                        ╚═ gargalo 10 Mbit/s
```

| Nó | Papel (VNF) | Interfaces |
|---|---|---|
| R1-Firewall | Controlo de acesso: bloqueia o PC-Intruso e tráfego não autorizado | eth0 10.0.1.1/24 · eth1 10.0.12.1/24 |
| R2-Classifier | Classificação: marca DSCP (VoIP → EF, Vídeo → AF41, Bulk → BE) | eth0 10.0.12.2/24 · eth1 10.0.23.2/24 |
| R3-Policer | Policiamento (token bucket) e escalonamento por prioridade (`tc htb`) na eth1 | eth0 10.0.23.3/24 · eth1 10.0.34.3/24 |
| R4-Monitor | Monitorização: recolha e exportação de métricas | eth0 10.0.34.4/24 · eth1 10.0.2.1/24 |
| Servidor | Destino de todo o tráfego (servidores iperf3) | eth0 10.0.2.10/24 |

Os routers usam OSPFv2 (zebra) e os PCs têm rota por omissão para o primeiro router da sua sub-rede.

### Decisões de desenho

- **A firewall vem antes do classificador.** O tráfego do intruso é descartado logo à entrada e não gasta recursos das VNFs seguintes.
- **Gargalo no link R4–SW2 (10 Mbit/s).** Sem congestionamento a QoS não tem efeito mensurável. O gargalo fica numa interface diferente daquela onde o R3 aplica o `tc`, para que a qdisc do CORE e a do policer não entrem em conflito. O R3 molda o tráfego ligeiramente abaixo do gargalo (cerca de 9,5 Mbit/s), por isso a fila forma-se no R3, onde as prioridades são controladas.

## O que está feito

- [x] Análise do enunciado e plano de trabalho
- [x] Ambiente CORE na VM
- [x] Topologia de cenário 1 (`.imn` e `.xml`)
- [x] Gargalo de 10 Mbit/s e reordenação da cadeia (Firewall → Classifier → Policer → Monitor)
- [x] `ESTADO.md` com o plano passo a passo e o agente `tp3-executor` (`.claude/agents/`)
- [x] Script de verificação de conectividade (`scripts/check_connectivity.sh`)
- [ ] Conectividade validada na VM
- [ ] Scripts de tráfego e baseline sem QoS
- [ ] Proposta (semana 3)

Os passos seguintes e o estado de cada um estão em [ESTADO.md](ESTADO.md).

## Estrutura do repositório

```
tp3_topologia.imn / .xml   topologia CORE
ESTADO.md                  plano e estado de cada passo
scripts/
  check_connectivity.sh    verificação de IPs, rotas OSPF, pings e qdiscs (passo 4)
sh/run.sh                  lançador de tráfego do grupo via vcmd (usa servidor.sh, bulk.sh, video.sh, voip.sh, ainda fora do repo)
.claude/agents/            agente tp3-executor (Claude Code)
```

Pastas previstas, criadas à medida que os passos avançam: `traffic/`, `vnfs/`, `experiments/`, `analysis/`, `docs/`.

## Como usar

1. Na VM, abrir `tp3_topologia.xml` (ou `.imn`) no CORE e arrancar a sessão.
2. Seguir os passos em [ESTADO.md](ESTADO.md). As instruções de execução de cada script vão sendo acrescentadas aqui.

### Verificar a conectividade

Esperar cerca de 40 s depois do Start, para o OSPF convergir. Depois, num terminal da VM fora dos nós, na raiz do repositório:

```bash
sudo bash scripts/check_connectivity.sh               # todos os nós, via vcmd
sudo bash scripts/check_connectivity.sh --firewall    # depois da VNF firewall: espera o PC-Intruso bloqueado
sudo bash scripts/check_connectivity.sh --sessao /tmp/pycore.1   # escolher a sessão
```

Se o `vcmd` não existir, abrir o terminal de um nó no CORE e correr `bash <repo>/scripts/check_connectivity.sh --local`, que verifica só esse nó. O script mostra uma linha `[OK]`, `[FALHA]` ou `[AVISO]` por verificação e sai com código 0 se não houver falhas. Para guardar evidência, redirecionar a saída para `experiments/connectivity/` com `tee`.

## Agente `tp3-executor`

Agente do Claude Code definido em [`.claude/agents/tp3-executor.md`](.claude/agents/tp3-executor.md). Lê o `ESTADO.md`, escolhe o próximo passo que pode fazer no repositório, implementa-o e atualiza o `ESTADO.md` e este README. Os passos marcados `VM` (executar no CORE) ficam para o grupo, porque o agente não corre o CORE. Para o usar, peça ao Claude Code algo como "usa o agente tp3-executor para avançar o próximo passo".
