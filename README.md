# QSI-TP3 — Implementação de mecanismos de QoS usando VNFs

Trabalho Prático 3 da UC **Qualidade de Serviço na Internet** (Universidade do Minho, 2026/2027).

O objetivo é construir uma cadeia de **VNFs** (funções de rede virtualizadas) que aplica QoS a tráfego
multimédia e best-effort numa rede emulada, e medir o impacto em latência, jitter, throughput e perda.

O progresso detalhado, passo a passo, está em **[ESTADO.md](ESTADO.md)**. O relatório final (rascunho completo, por rever pelo grupo) está em **[relatorio/relatorio.pdf](relatorio/relatorio.pdf)**.

## Ambiente

- **Emulador:** [CORE](https://github.com/coreemu/core), numa VM Linux. Cada nó do CORE é um namespace Linux, por isso cada VNF é uma função de rede em software, sem hardware físico.
- **Versão do CORE:** 7.5.2 (202111010). O `vcmd` está disponível e permite correr comandos em qualquer nó a partir de um terminal da VM. O limite de débito de um link é aplicado na veth do lado do host (namespace principal da VM), não dentro do nó, e só limita um sentido (ver "Gargalo").
- **Repositório na VM:** `/home/core/qsi` ou a pasta partilhada do VirtualBox `/media/sf_QSI-TP3` (a mesma pasta do repositório no Windows). Os comandos abaixo usam `/home/core/qsi`, mas qualquer dos dois serve: os scripts resolvem os caminhos (outros scripts, `experiments/`) a partir da própria localização, por isso não dependem de um caminho fixo nem do diretório atual. Usar sempre caminhos absolutos, porque o terminal de um nó do CORE não abre na raiz do repositório. Na pasta partilhada (`vboxsf`) o `chown` dos resultados não tem efeito (os ficheiros já pertencem ao utilizador da VM), o que não é problema.
- **Ferramentas previstas:** iperf3 (tráfego), iptables/nftables (controlo de acesso), Python com NetfilterQueue (NFQUEUE) e Scapy (classificação DSCP no R2), `tc` (policiamento e escalonamento), sFlow, Prometheus e Grafana em Docker (monitorização), sonda UDP de eco (RTT por classe) e um controlador de escalonamento dinâmico sobre o `tc`.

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
| R1-Firewall | Controlo de acesso pelo emissor: aceita dos PCs legítimos, só para 10.0.2.10, 5201/udp+tcp e 5202/udp+tcp (o iperf3 usa um canal de controlo TCP na mesma porta), 5203/tcp, 5211–5213/udp (sondas de RTT) e ping com limite de taxa, mais as respostas por estado; identifica o PC-Intruso (10.0.1.13) pela origem e pelos serviços não autorizados (ex.: 22/tcp, 80/tcp); descarta e regista o resto | eth0 10.0.1.1/24 · eth1 10.0.12.1/24 |
| R2-Classifier | Classificação pelo destino, em Python (`classifier.py` via NFQUEUE): marca DSCP por IP de destino + protocolo + porta (udp/5201 VoIP → EF, udp/5202 Vídeo → AF41, tcp/5203 Bulk e restante → BE) | eth0 10.0.12.2/24 · eth1 10.0.23.2/24 |
| R3-Policer | Policiamento (token bucket) e escalonamento por prioridade (`tc htb`) na eth1 | eth0 10.0.23.3/24 · eth1 10.0.34.3/24 |
| R4-Monitor | Monitorização: regras de contagem por classe DSCP (iptables mangle, só contam) e exporter Prometheus (`exporter.py`, porta 9100 no nó), com proxy na VM (porta 9101) | eth0 10.0.34.4/24 · eth1 10.0.2.1/24 |
| Servidor | Destino de todo o tráfego (servidores iperf3) | eth0 10.0.2.10/24 |

Os routers usam OSPFv2 (zebra) e os PCs têm rota por omissão para o primeiro router da sua sub-rede.

### Decisões de desenho

- **A firewall vem antes do classificador.** O tráfego do intruso é descartado logo à entrada e não gasta recursos das VNFs seguintes.
- **Classificação pelo destino.** O R2 marca o DSCP pelo serviço de destino (IP de destino + protocolo + porta), porque na Internet é o serviço que define a classe, não o IP de quem envia. O R3 lê só o DSCP e nunca olha para IPs; os IPs dos PCs servem só para gerar tráfego e para as medições.
- **Intruso identificado pela origem.** A exceção é o controlo de acesso: o R1 olha para o emissor (10.0.1.13) e para os serviços não autorizados que tenta usar, porque decidir quem pode entrar na rede é uma questão de quem envia. A proposta entregue ainda descreve classificação por origem; a mudança é explicada no relatório de progresso.
- **Gargalo no link R4–SW2 (10 Mbit/s).** Sem congestionamento a QoS não tem efeito mensurável. O limite do CORE no l9 só atua no sentido Servidor → clientes, por isso o sentido clientes → Servidor (o do tráfego de QoS) é limitado por um `tc tbf` de 10 Mbit/s na saída da eth1 do R4, aplicado por `scripts/bottleneck.sh` depois de cada Start. O gargalo fica numa interface diferente daquela onde o R3 aplica o `tc`, para que as qdiscs do gargalo e a do policer não entrem em conflito. O R3 molda o tráfego ligeiramente abaixo do gargalo (cerca de 9,5 Mbit/s), por isso a fila forma-se no R3, onde as prioridades são controladas.

## O que está feito

- [x] Análise do enunciado e plano de trabalho
- [x] Ambiente CORE na VM
- [x] Topologia de cenário 1 (`.imn` e `.xml`)
- [x] Gargalo de 10 Mbit/s e reordenação da cadeia (Firewall → Classifier → Policer → Monitor)
- [x] `ESTADO.md` com o plano passo a passo e o agente `tp3-executor` (`.claude/agents/`)
- [x] Script de verificação de conectividade (`scripts/check_connectivity.sh`), com gravação automática do resultado
- [x] Conectividade validada na VM: 60 OK, 0 FALHA (`experiments/connectivity/check_20261108_155239.txt`, versão do script antes da verificação do tbf; com o tbf o esperado é 61 OK)
- [x] Limite de 10 Mbit/s presente no link R4–SW2
- [x] Gargalo testado com iperf3 (passo 4a): o limite do CORE só atua no sentido Servidor → clientes (9,61 Mbit/s); clientes → Servidor deu 654 Mbit/s (`experiments/connectivity/iperf_up.txt`, `iperf_down.txt`)
- [x] Mitigação: tbf de 10 Mbit/s na eth1 do R4 (`scripts/bottleneck.sh`), verificado pelo `check_connectivity.sh`
- [x] Gargalo validado nos dois sentidos com o tbf: 9,53 Mbit/s clientes → Servidor e 9,61 Mbit/s Servidor → clientes; conectividade com 61 OK, 0 FALHA (`experiments/connectivity/*_tbf.txt`, `check_20261122_021317.txt`); RTT sem carga ~0,45 ms (`ping_voip_sem_carga_20261122.txt`)
- [x] Scripts de tráfego em `traffic/` (servidores iperf3, VoIP, Vídeo, Bulk, Intruso e lançador `run.sh`), testados na VM: VoIP 0,100 Mbit/s, vídeo 5,00 Mbit/s e bulk 9,51 Mbit/s isolados, sem perda
- [x] Sonda de RTT por classe (`traffic/rtt_probe.py`, eco UDP em 5211–5213), integrada no `servidor.sh` e no `run.sh`, testada na VM: p95 ~0,5–0,8 ms sem carga
- [x] Script da baseline sem QoS (`scripts/baseline.sh`, 3 x 60 s, resumo agregado por classe com `scripts/baseline_resumo.py`), testado na VM num ensaio curto, com a deteção de VNFs ativas (código 3)
- [x] Script de análise (`analysis/analisar.py`, passo 8): CSV tidy e gráficos por classe e sonda, com modo de comparação entre experiências, testado na VM sobre dados reais
- [x] Bateria de testes no CORE (`testes/`, passo 8a): T01–T11 corridos na VM em 2026-12-02, 11/11 PASSOU (`experiments/testes/20261202_175352/RESUMO.txt`)
- [x] Comportamento sem QoS observado (T08, 30 s): as sondas EF, AF41 e BE ficam todas com RTT p50 ~100 ms e p95 ~110 ms (fila do tbf cheia, sem diferenciação entre classes), contra ~0,4 ms sem carga
- [x] Baseline completa sem QoS executada na VM (passo 7, 3 x 60 s): `experiments/baseline/20261206_001357/`, sondas EF/AF41/BE todas com RTT p50 ≈ 99 ms (sem diferenciação)
- [x] VNF Controlo de Acesso no R1 (`vnfs/firewall/`, passo 11): cadeias iptables próprias (`QOS_FW`), ativar/desativar idempotentes, contadores por regra, teste isolado T12; testado na VM: T12 PASSOU (`experiments/testes/20261202_183416/`)
- [x] VNF Classificação no R2 em Python (`vnfs/classifier/`, passo 12): `classifier.py` ligado a uma fila NFQUEUE (iptables mangle, `--queue-bypass`), marca DSCP pelo destino (tabela `CLASSES` no topo do ficheiro), preserva ECN, motores `bytes` e `scapy`, estatísticas por classe; `verificar_dscp.py` confirma as marcas no R3; teste T13 com a comparação sem VNF / bytes / scapy. testado na VM: T13 PASSOU (`experiments/testes/20261204_122139/`); sonda EF p95 0,66 ms sem VNF, 0,77 ms com bytes, 1,40 ms com scapy
- [x] VNF Policiamento + Escalonamento no R3 (`vnfs/policer/`, passo 13): `tc htb` a 9,5 Mbit/s na eth1 com classes EF (prioridade), AF41 (policer token bucket) e BE, filtros só por DSCP, ativar/desativar idempotentes, contadores por classe; teste T14 com a cadeia R1+R2+R3. testado na VM: T14 PASSOU (`experiments/testes/20261206_004609/`), sonda EF 0,36 ms contra ~99 ms na baseline
- [x] Script `scripts/cadeia.sh` que liga/desliga a cadeia completa R1 → R2 → R3 → R4 por ordem (passo 15), testado na VM no T15
- [x] Gráficos do `analisar.py` sem sobreposição do título e com as legendas fora dos dados (PNG da baseline regenerados)
- [x] VNF Monitorização no R4 (`vnfs/monitor/`, passo 14): exporter Prometheus só com biblioteca padrão (interfaces, tbf do gargalo, débito por classe DSCP das regras de contagem na mangle do R4), proxy na VM para o Prometheus (porta 9101), coletor de séries em CSV (`monitor.sh recolher`, `run.sh --monitor`), teste T15. testado na VM: T15 PASSOU (`experiments/testes/20261216_172455/`), bytes por classe batem com o tráfego (tx / soma = 1,011)
- [x] Experiência antes/depois (passo 18, **testada na VM**: `experiments/qos/20261216_181241/comparacao/tabela.md`, sonda EF p50 99 → 0,42 ms): `scripts/experiencia_qos.sh` (= `baseline.sh --com-qos`) corre a mesma experiência da baseline com a cadeia ativa, desativa-a no fim e gera a comparação (`comparacao/tabela.md` e gráficos lado a lado); opções `--rapido` e `--agressivo`
- [x] Proposta da Fase 1 em Typst (`docs/proposta.typ`), entregue (commit `60450c0`)
- [x] Relatório final em Typst (`relatorio/relatorio.typ` → `relatorio/relatorio.pdf`, cópia em `docs/relatorio.pdf`, formato LNCS, 15 páginas, passo 22), com o link do vídeo (https://youtu.be/tPKFPJzVfrE).
- [x] Decisão de classificação revista: R2 por destino, Intruso por origem no R1 (2026-11-17)

Planeados a partir dos slides de apresentação (2026-11-20): sFlow no R4 (14a), Prometheus e Grafana em Docker (14b) e escalonamento dinâmico (19a).

Extensão futura (bónus, ainda não implementada): classificação por aprendizagem automática, treinada com as métricas por fluxo recolhidas no R4 (passo F1 no [ESTADO.md](ESTADO.md)).

Os passos seguintes e o estado de cada um estão em [ESTADO.md](ESTADO.md).

## Estrutura do repositório

```
tp3_topologia.imn / .xml   topologia CORE
ESTADO.md                  plano e estado de cada passo
scripts/
  check_connectivity.sh    verificação de IPs, rotas OSPF, pings e qdiscs do gargalo (passo 4)
  bottleneck.sh            tbf de 10 Mbit/s na saída da eth1 do R4 (gargalo clientes -> Servidor, passo 4a)
  baseline.sh              experiência baseline sem QoS (VM, via vcmd): tbf, VNFs inativas, N repetições do run.sh (passo 6);
                           --com-qos: a mesma experiência com a cadeia ativa (passo 18); --rapido, --agressivo
  experiencia_qos.sh       atalho para baseline.sh --com-qos (passo 18)
  baseline_resumo.py       resumo agregado das repetições (média e desvio por classe e sonda, limites da proposta;
                           com QoS também police/classes do R3 e bytes por classe do monitor)
  comparar_qos.py          tabela antes/depois em Markdown (comparacao/tabela.md, passo 18)
  cadeia.sh                ativar | desativar | estado da cadeia R1 -> R2 -> R3 -> R4 (via vcmd; passo 15)
traffic/                   geração de tráfego e medição de RTT (passos 5 e 5a)
  run.sh                   lançador (VM, via vcmd): servidor, bulk adiantado, VoIP + vídeo + 3 sondas de RTT,
                           ping e intruso opcionais, resumo
  servidor.sh              nó Servidor: iperf3 -s -D em 5201, 5202, 5203 e eco das sondas em 5211-5213/udp
                           (idempotente, --estado, --parar, --sem-eco)
  rtt_probe.py             sonda de RTT por classe (Python 3): modo servidor (eco UDP) e cliente (RTT, jitter, perda)
  voip.sh                  PC-VoIP: UDP 100 kbit/s, payload 160 B, para 5201
  video.sh                 PC-Video: UDP 5 Mbit/s, para 5202
  bulk.sh                  PC-Bulk: TCP sem limite, para 5203
  intruso.sh               PC-Intruso: tentativas a 22/80/5201-5203 tcp, UDP e ping (--firewall para o passo 11;
                           --portas, --udp, --sem-udp, --sem-ping para testar também os PCs legítimos)
vnfs/                      VNFs da cadeia (passos 11-15)
  firewall/                VNF Controlo de Acesso no R1-Firewall (passo 11, iptables filter)
    firewall.sh            regras e ações ativar | desativar | estado | zerar (VM via vcmd ou --local no R1)
    ativar.sh, desativar.sh, estado.sh   atalhos para firewall.sh <ação>
    teste.sh               teste isolado (atalho para testes/T12_firewall.sh)
  classifier/              VNF Classificação no R2-Classifier (passo 12, Python + NFQUEUE)
    classifier.py          o classificador: tabela CLASSES (destino -> rótulo EF/AF41/BE), motores bytes e scapy, estatísticas
    classifier.sh          ativar | desativar | estado (regra NFQUEUE na mangle do R2 e arranque do Python, via vcmd ou --local)
    verificar_dscp.py      capturar (conta DSCP/ECN por serviço no R3) e enviar (UDP já marcado, para testar a remarcação)
  policer/                 VNF Policiamento + Escalonamento no R3-Policer (passo 13, tc htb + police)
    policer.sh             estrutura tc e ações ativar | desativar | estado (VM via vcmd ou --local no R3)
    ativar.sh, desativar.sh, estado.sh   atalhos para policer.sh <ação>
    teste.sh               teste isolado (atalho para testes/T14_policer.sh)
  monitor/                 VNF Monitorização no R4-Monitor (passo 14, iptables de contagem + exporter Prometheus)
    monitor.sh             ativar | desativar | estado | recolher (VM via vcmd, com o proxy, ou --local no R4)
    exporter.py            exporter /metrics (servir, no R4), proxy na VM (via vcmd), obter, uma-vez, estado, parar
    coletor.py             grava /metrics em CSV durante uma experiência (metricas.csv, debito.csv, resumo.txt)
    ativar.sh, desativar.sh, estado.sh   atalhos para monitor.sh <ação>
    teste.sh               teste isolado (atalho para testes/T15_monitor.sh)
analysis/                  análise dos resultados (passo 8; corre fora do CORE)
  analisar.py              JSON do iperf3 + sondas -> CSV tidy e gráficos PNG; --comparar et=pasta ...
  tests/                   gerar_dados.py (dados fictícios com a estrutura real) e test_analisar.py (unittest)
testes/                    bateria de testes no CORE (passo 8a; ver testes/README.md)
  correr_todos.sh          corre T01..T15 (ou uma lista) e grava RESUMO.txt
  T01_..T15_*.sh           um teste por script: conectividade, gargalo, servidor, classes, sondas, run.sh,
                           baseline, análise, firewall (T12), classificador (T13), policer + cadeia (T14),
                           monitor + cadeia completa (T15)
  lib.sh, util.py          funções comuns e extração de métricas
experiments/
  connectivity/            resultados de check_connectivity.sh (check_<AAAAMMDD_HHMMSS>.txt), testes iperf3 do
                           gargalo (iperf_up.txt, iperf_down.txt; com o tbf: iperf_*_tbf.txt) e RTT sem carga
                           (ping_voip_sem_carga_20261122.txt)
  traffic/<AAAAMMDD_HHMMSS>[_etiqueta]/   resultados de traffic/run.sh (JSON do iperf3, rtt_<classe>.csv/.json
                                          das sondas, meta, resumo)
  baseline/<AAAAMMDD_HHMMSS>/             resultados de scripts/baseline.sh: meta.txt, vnfs.txt, tbf_*.txt,
                                          r1/, r2/, ... (uma pasta do run.sh por repetição), resumo.txt,
                                          agregado.json, baseline.log (sufixos _agressivo, _rapido)
  qos/<AAAAMMDD_HHMMSS>/                  resultados de scripts/experiencia_qos.sh: a mesma estrutura, mais
                                          cadeia_*.txt, tc_r3_*.txt, rK/monitor/ e comparacao/ (tabela.md,
                                          CSV e PNG da comparação com a baseline)
  <pasta>/analise/                        saída de analysis/analisar.py (CSV e PNG)
  <pasta do run.sh>/monitor/              séries do R4 com run.sh --monitor (metricas.csv, debito.csv, resumo.txt)
  monitor/<AAAAMMDD_HHMMSS>/              saída de vnfs/monitor/monitor.sh recolher (mesmos ficheiros)
  comparacoes/<data>_<et1>_vs_<et2>/      saída de analisar.py --comparar
  testes/<AAAAMMDD_HHMMSS>/               resultados da bateria de testes: RESUMO.txt, TXX.txt e TXX/
relatorio/                 relatório final (passo 22), formato LNCS, compila sozinho:
  relatorio.typ            texto: typst compile relatorio/relatorio.typ  (gera relatorio/relatorio.pdf)
  lncs.typ                 modelo LNCS (sem pacotes externos)
  img/                     gráficos (res_*.png, de experiments/qos/.../comparacao/) e capturas do Grafana
  relatorio.pdf            relatório compilado (15 páginas)
docs/
  proposta.typ             proposta da Fase 1 (Typst): typst compile docs/proposta.typ
  classifier_explicacao.md o que foi feito no classificador (passo 12) e porquê
  img/                     imagens da proposta (gantt.png; topologia.png não está no repo, porque o PDF entregue
                           foi compilado online, por isso a compilação local da proposta falha sem ela) e do
                           relatório (res_*.png, cópias dos gráficos de experiments/qos/20261216_181241/comparacao/)
.claude/agents/            agente tp3-executor (Claude Code)
```

Pasta prevista, criada à medida que os passos avançam: `monitoring/` (Docker: Prometheus e Grafana, passo 14b).

## Como usar

Ordem depois de abrir a topologia:

1. Na VM, abrir `tp3_topologia.xml` (ou `.imn`) no CORE e carregar em Start.
2. Esperar cerca de 40 s, para o OSPF convergir.
3. Aplicar o gargalo: `sudo bash /home/core/qsi/scripts/bottleneck.sh` (não persiste entre sessões).
4. Verificar: `sudo bash /home/core/qsi/scripts/check_connectivity.sh`.
5. Seguir os passos em [ESTADO.md](ESTADO.md). As instruções de execução de cada script vão sendo acrescentadas aqui.

### Gargalo de 10 Mbit/s

O `bandwidth` do link l9 no CORE só limita o sentido Servidor → clientes. O `bottleneck.sh` limita o outro sentido com `tc tbf rate 10mbit burst 15k latency 100ms` na saída da eth1 do R4-Monitor. O `latency 100ms` define o tamanho da fila, que tem de ser grande para a latência do VoIP piorar na baseline. A qdisc desaparece com o Stop, por isso é preciso voltar a aplicá-la depois de cada Start. Num terminal da VM, fora dos nós:

```bash
sudo bash /home/core/qsi/scripts/bottleneck.sh                  # aplicar (idempotente)
sudo bash /home/core/qsi/scripts/bottleneck.sh --show           # tc -s qdisc show dev eth1 no R4
sudo bash /home/core/qsi/scripts/bottleneck.sh --off            # remover
sudo bash /home/core/qsi/scripts/bottleneck.sh --sessao /tmp/pycore.1   # escolher a sessão
```

No terminal do nó R4-Monitor: `bash /home/core/qsi/scripts/bottleneck.sh --local` (aceita `--off` e `--show`). Noutro nó, o script recusa correr.

### Verificar a conectividade

Esperar cerca de 40 s depois do Start, para o OSPF convergir, e aplicar o gargalo. Depois, num terminal da VM fora dos nós:

```bash
sudo bash /home/core/qsi/scripts/check_connectivity.sh               # todos os nós, via vcmd
sudo bash /home/core/qsi/scripts/check_connectivity.sh --firewall    # com a VNF firewall ativa (passo 11): ver abaixo
sudo bash /home/core/qsi/scripts/check_connectivity.sh --sessao /tmp/pycore.1   # escolher a sessão
sudo bash /home/core/qsi/scripts/check_connectivity.sh --no-save     # só no ecrã, sem gravar ficheiro
```

Com `--firewall`, o PC-Intruso e o ping do Servidor ao PC-VoIP (ligação iniciada do lado do Servidor) têm de ficar bloqueados, e o R1 tem de ter a cadeia `QOS_FW` ligada à FORWARD. Os PCs legítimos continuam a chegar ao Servidor. Esperado: 62 OK, 0 FALHA.

O gargalo é verificado nos dois sentidos: o tbf na eth1 do R4 (`[AVISO]` se faltar, com a dica de correr o `bottleneck.sh`) e o limite do CORE na veth do host (`[FALHA]` se faltar).

O script mostra uma linha `[OK]`, `[FALHA]` ou `[AVISO]` por verificação e sai com código 0 se não houver falhas. Cada execução grava o mesmo output em `experiments/connectivity/check_<AAAAMMDD_HHMMSS>.txt`, seja qual for o diretório atual, e imprime o caminho no fim. O ficheiro fica com o dono do utilizador que chamou o `sudo`. Basta fazer commit desse ficheiro como evidência.

Para verificar um único nó, abrir o terminal desse nó no CORE e correr `bash /home/core/qsi/scripts/check_connectivity.sh --local`.

### Validar o gargalo (passo 4a)

Com o gargalo aplicado, no terminal do Servidor `iperf3 -s`, e no terminal do PC-Bulk:

```bash
iperf3 -c 10.0.2.10 -t 10    | tee /home/core/qsi/experiments/connectivity/iperf_up_tbf.txt
iperf3 -c 10.0.2.10 -t 10 -R | tee /home/core/qsi/experiments/connectivity/iperf_down_tbf.txt
```

Os dois sentidos devem ficar em cerca de 9,5 a 10 Mbit/s na linha `receiver` (resultado de 2026-11-22: 9,53 e 9,61 Mbit/s). Se o repositório estiver em `/home/core/qsi` (e não na pasta partilhada), os ficheiros ficam com dono root e é preciso `sudo chown core:core /home/core/qsi/experiments/connectivity/*.txt` antes do commit; na pasta partilhada `vboxsf` (`/media/sf_QSI-TP3`) o `chown` não tem efeito nem é preciso.

### Gerar tráfego (passo 5)

Com a sessão em Start e o gargalo aplicado, num terminal da VM fora dos nós:

```bash
sudo bash /home/core/qsi/traffic/run.sh                      # VoIP + vídeo + bulk + 3 sondas de RTT, 30 s
sudo bash /home/core/qsi/traffic/run.sh -t 60                # duração da medição
sudo bash /home/core/qsi/traffic/run.sh --so voip,bulk       # só algumas classes (voip,video,bulk)
sudo bash /home/core/qsi/traffic/run.sh --intruso            # mais as tentativas do PC-Intruso
sudo bash /home/core/qsi/traffic/run.sh --sem-sondas --ping  # sem sondas, com ping (diagnóstico)
sudo bash /home/core/qsi/traffic/run.sh --etiqueta baseline  # sufixo na pasta de resultados
sudo bash /home/core/qsi/traffic/run.sh --video-taxa 7M --bulk-fluxos 2   # vídeo acima do contrato, 2 fluxos TCP
sudo bash /home/core/qsi/traffic/run.sh --saida /home/core/qsi/experiments/x   # pasta de resultados fixa
```

O `run.sh` arranca no Servidor os servidores iperf3 (um por porta) e o eco das sondas, lança o bulk 5 s antes, para encher a fila, e depois o VoIP, o vídeo e as 3 sondas de RTT em simultâneo. No fim mostra um resumo por classe (débito, jitter, perda, retransmissões) e por sonda (RTT p50/p95, jitter, perda). Os resultados ficam em `experiments/traffic/<AAAAMMDD_HHMMSS>/`, com o JSON do iperf3 de cada classe e o `rtt_<classe>.csv`/`.json` de cada sonda. Os parâmetros (duração, IPs, portas, taxas) estão no topo de cada script.

### Medir o RTT por classe (passo 5a)

O ping é ICMP e o R2 marca-o como BE, por isso não mede a latência do VoIP. A sonda `traffic/rtt_probe.py` envia pacotes UDP pequenos (20 pkt/s, 64 B) para um eco no Servidor, em portas que o R2 classifica como cada classe: 5211/udp → EF (do PC-VoIP), 5212/udp → AF41 (do PC-Video), 5213/udp → BE (do PC-Bulk). O RTT é medido no próprio PC, sem relógios sincronizados. As 3 sondas correm sempre com o `run.sh`, mesmo com `--so`, para comparar as classes; `--sem-sondas` desliga-as. À mão, nos terminais dos nós:

```bash
python3 /home/core/qsi/traffic/rtt_probe.py servidor --daemon      # Servidor (o servidor.sh já o faz; --estado, --parar)
python3 /home/core/qsi/traffic/rtt_probe.py cliente --classe ef -t 10                # PC-VoIP: resumo JSON no ecrã
python3 /home/core/qsi/traffic/rtt_probe.py cliente --classe be -t 30 -r 50 -l 200 \
    --csv /home/core/qsi/experiments/rtt_be.csv --json /home/core/qsi/experiments/rtt_be.json   # PC-Bulk
```

O CSV tem uma linha por pacote (`seq,t_envio_s,t_envio_unix,rtt_ms`, `rtt_ms` vazio se perdido) e o JSON o resumo: enviados, recebidos, perda %, RTT min/média/p50/p95/p99/max, jitter (média de |RTT_i − RTT_{i−1}|), duplicados, fora de ordem e tardios (resposta depois do timeout de 1 s, contada como perda).

Cada script também corre à mão no terminal do seu nó (`-h` mostra as opções), por exemplo:

```bash
bash /home/core/qsi/traffic/servidor.sh            # Servidor: iperf3 + eco das sondas (--estado, --parar, --sem-eco)
bash /home/core/qsi/traffic/voip.sh -t 10          # PC-VoIP (texto; -o FICH grava JSON)
bash /home/core/qsi/traffic/intruso.sh --firewall  # PC-Intruso: espera tudo bloqueado (passo 11)
```

### Baseline sem QoS (passos 6 e 7)

Com a sessão em Start (~40 s para o OSPF) e sem VNFs ativas, num terminal da VM fora dos nós:

```bash
sudo bash /home/core/qsi/scripts/baseline.sh                 # 3 repetições de 60 s (metodologia da proposta)
sudo bash /home/core/qsi/scripts/baseline.sh -n 1 -t 10 -p 0 # ensaio curto
sudo bash /home/core/qsi/scripts/baseline.sh --intruso       # com o PC-Intruso em cada repetição
sudo bash /home/core/qsi/scripts/baseline.sh --forcar        # continua mesmo com VNFs ativas (fica registado)
python3 /home/core/qsi/scripts/baseline_resumo.py /home/core/qsi/experiments/baseline/<AAAAMMDD_HHMMSS>   # refazer o resumo
```

O script confirma a sessão (ping do PC-VoIP ao Servidor), aplica o tbf do gargalo e grava os contadores antes, depois de cada repetição e no fim, e confirma que nenhuma VNF está ativa (R1 sem a cadeia `QOS_FW` da firewall ligada à FORWARD nem outras regras FORWARD além de ACCEPT, R2 sem regras mangle, R3 eth1 sem qdisc de QoS); se houver, aborta com código 3. Depois arranca o Servidor e corre o `traffic/run.sh` N vezes (`--etiqueta baseline_rK`), com uma pausa entre repetições (`-p`, 15 s por omissão). No fim mostra, por classe e por sonda, a média e o desvio entre repetições do débito, perda, jitter e RTT p50/p95, e compara com os limites da proposta. Tudo fica em `experiments/baseline/<AAAAMMDD_HHMMSS>/`; basta fazer commit dessa pasta.

### Análise dos resultados (passo 8)

Corre fora do CORE, sobre pastas já gravadas, na VM (sem sudo) ou no Windows. Precisa de Python 3.7+ e do matplotlib para os gráficos (`sudo apt install python3-matplotlib` na VM, `pip install matplotlib` no Windows); sem matplotlib gera só os CSV.

```bash
python3 /home/core/qsi/analysis/analisar.py /home/core/qsi/experiments/baseline/<data>       # -> <pasta>/analise/
python3 /home/core/qsi/analysis/analisar.py /home/core/qsi/experiments/traffic/<data> -o /tmp/a
python3 /home/core/qsi/analysis/analisar.py --comparar baseline=/home/core/qsi/experiments/baseline/<X> \
    cadeia=/home/core/qsi/experiments/<...>/<Y>                    # -> experiments/comparacoes/<data>_baseline_vs_cadeia/
python3 -m unittest discover -s analysis/tests -v                  # teste sobre dados fictícios
```

Gera `resumo_classes.csv`, `resumo_sondas.csv`, `series_iperf.csv` (1 s), `rtt_pacotes.csv`, `tbf.csv` e `agregado.csv`, e os gráficos `debito_tempo.png`, `rtt_tempo.png`, `rtt_cdf.png`, `perda_jitter.png`, `debito_classes.png` (débito por classe, média ± desvio) e `rtt_percentis.png` (RTT p50/p95/p99 por sonda, em escala log quando os valores variam muito). O `perda_jitter.png` tem as linhas dos requisitos: VoIP jitter ≤ 30 ms, perda ≤ 1 % e RTT ≤ 150 ms. Com várias repetições, as barras são média ± desvio entre repetições e a CDF junta os pacotes de todas.

### VNF Controlo de Acesso no R1 (passo 11)

A firewall do R1 olha para o emissor. Os PCs legítimos (10.0.1.10–12, entrada pela eth0) só podem abrir ligações para 10.0.2.10 em 5201/udp+tcp, 5202/udp+tcp (dados e controlo do iperf3), 5203/tcp, 5211–5213/udp (sondas) e ping limitado a 10/s. O PC-Intruso (10.0.1.13) é descartado em tudo, com contadores por serviço tentado (22, 80, 5201–5203, sondas, ICMP). As respostas passam pela regra `ESTABLISHED,RELATED`. Os restantes pacotes são registados (`LOG`, com limite) e descartados. As regras ficam em cadeias próprias (`QOS_FW`, `QOS_FW_INTRUSO`, `QOS_FW_SERV`), ligadas à FORWARD por um único salto. A política da FORWARD não muda, por isso desativar repõe a tabela como estava. A lista ordenada das regras está no cabeçalho de `vnfs/firewall/firewall.sh`. Num terminal da VM, fora dos nós:

```bash
sudo bash /home/core/qsi/vnfs/firewall/ativar.sh                   # ativar (idempotente; contadores a zero)
sudo bash /home/core/qsi/vnfs/firewall/estado.sh                   # regras com contadores (evidência); código 3 se inativa
sudo bash /home/core/qsi/vnfs/firewall/desativar.sh                # desativar (idempotente)
sudo bash /home/core/qsi/vnfs/firewall/ativar.sh --anti-spoofing   # mais rp_filter=1 no R1 (reposto ao desativar)
sudo bash /home/core/qsi/vnfs/firewall/estado.sh --log-host        # liga o LOG das namespaces na VM (dmesg | grep FW-)
sudo bash /home/core/qsi/vnfs/firewall/teste.sh                    # teste isolado (= testes/T12_firewall.sh)
```

No terminal do nó R1-Firewall: `bash /home/core/qsi/vnfs/firewall/firewall.sh ativar --local` (também aceita `desativar`, `estado` e `zerar`). Noutro nó, o script recusa correr. Para ver o efeito à mão, com a firewall ativa:

```bash
sudo vcmd -c /tmp/pycore.<N>/PC-Intruso -- bash /home/core/qsi/traffic/intruso.sh --firewall     # tudo [OK] (bloqueado), código 0
sudo vcmd -c /tmp/pycore.<N>/PC-VoIP -- bash /home/core/qsi/traffic/intruso.sh --portas 22,80 --sem-udp --sem-ping --firewall
sudo bash /home/core/qsi/scripts/check_connectivity.sh --firewall   # 62 OK, 0 FALHA
sudo bash /home/core/qsi/vnfs/firewall/estado.sh                    # contadores fwi-* (intruso) e fw-drop a subir
```

O `LOG` dentro de um nó do CORE só aparece no `dmesg` da VM com `net.netfilter.nf_log_all_netns=1` (opção `--log-host`). Os contadores por regra funcionam sempre. A firewall também se perde com o Stop da sessão.

### VNF Classificação no R2 (passo 12)

O R2 dá a cada pacote um rótulo pelo destino e escreve-o no DSCP. Uma regra na tabela mangle do R2 (`-i eth0 -j NFQUEUE --queue-num 0 --queue-bypass`) entrega ao `classifier.py` os pacotes que vêm do R1. O programa lê o IP, o protocolo e a porta de destino, procura o rótulo na tabela `CLASSES` (no topo do ficheiro), escreve o DSCP sem mexer nos bits ECN e devolve o pacote ao kernel.

| Destino 10.0.2.10 | Rótulo (DSCP) |
|---|---|
| udp/5201 (VoIP), udp/5211 (sonda EF) | EF (46) |
| udp/5202 (vídeo), udp/5212 (sonda AF41) | AF41 (34) |
| tcp/5203 (bulk), udp/5213 (sonda BE), tudo o resto | BE (0) |

- Pacotes que chegam já marcados são corrigidos, por isso um cliente não se pode dar prioridade.
- Se o Python parar, os pacotes passam sem marca (`--queue-bypass`) em vez de se perderem.
- Há dois motores com o mesmo resultado: `bytes` (omissão, lê os bytes diretamente) e `scapy` (para comparar a sobrecarga).

Dependências na VM (uma vez; os nós usam o Python da VM):

```bash
sudo apt install build-essential python3-dev python3-pip libnetfilter-queue-dev libnfnetlink-dev
```

```bash
sudo pip3 install NetfilterQueue scapy
```

Num terminal da VM, fora dos nós:

```bash
sudo bash /home/core/qsi/vnfs/classifier/classifier.sh ativar                 # motor bytes
sudo bash /home/core/qsi/vnfs/classifier/classifier.sh ativar --motor scapy   # motor Scapy
sudo bash /home/core/qsi/vnfs/classifier/classifier.sh estado                 # regra, fila e estatísticas; código 3 se inativa
sudo bash /home/core/qsi/vnfs/classifier/classifier.sh desativar
```

As estatísticas (pacotes e remarcações por classe, tempo no Python por pacote) ficam em `/tmp/qsi-cls/R2-Classifier.json`, reescritas a cada segundo. Para ver as marcas à mão, à entrada do R3, enquanto corre tráfego (por exemplo `traffic/run.sh -t 10`):

```bash
sudo vcmd -c /tmp/pycore.<N>/R3-Policer -- python3 /home/core/qsi/vnfs/classifier/verificar_dscp.py capturar -i eth0 -t 15 --json /tmp/dscp.json
```

Como a regra fica na mangle do R2, o `baseline.sh` deteta o classificador ativo e recusa correr. O classificador perde-se com o Stop da sessão. O porquê das escolhas está em [`docs/classifier_explicacao.md`](docs/classifier_explicacao.md).

### VNF Policiamento + Escalonamento no R3 (passo 13)

O R3 escalona e policia o tráfego na saída da eth1 (para o R4) e só lê o DSCP marcado pelo R2. A raiz é um `htb` a 9,5 Mbit/s, abaixo dos 10 Mbit/s do tbf do R4, por isso a fila forma-se no R3, onde há prioridades.

| Classe | DSCP (filtro u32) | rate / ceil | prio | Fila | Extra |
|---|---|---|---|---|---|
| 1:10 EF | 46 (`dsfield 0xb8 0xfc`), mais CS6/CS7 do OSPF | 1 Mbit/s / 9,5 | 0 | pfifo 20 | servida primeiro |
| 1:20 AF41 | 34 (`dsfield 0x88 0xfc`) | 5,3 Mbit/s / 9,5 | 1 | pfifo 40 | `police rate 5300kbit burst 30k drop` |
| 1:30 BE | resto (omissão) | 3,2 Mbit/s / 9,5 | 2 | pfifo 30 | |

O policer do vídeo está a 5300kbit e não a 5mbit porque o `tc` conta os cabeçalhos: 5 Mbit/s de dados do iperf3 ocupam ~5,18 Mbit/s no fio. O BE usa `pfifo` e não `fq_codel`, porque o fq_codel daria à sonda BE quase o mesmo RTT da EF e esconderia o efeito das prioridades. O porquê de cada valor está no cabeçalho de `vnfs/policer/policer.sh`. Num terminal da VM, fora dos nós:

```bash
sudo bash /home/core/qsi/vnfs/policer/ativar.sh                    # ativar (idempotente; contadores a zero)
sudo bash /home/core/qsi/vnfs/policer/estado.sh                    # tc -s qdisc/class/filter + resumo por classe; código 3 se inativo
sudo bash /home/core/qsi/vnfs/policer/desativar.sh                 # a eth1 do R3 volta a noqueue
sudo bash /home/core/qsi/vnfs/policer/ativar.sh --police 6mbit --burst 50k   # outro contrato para o vídeo
sudo bash /home/core/qsi/vnfs/policer/teste.sh                     # teste isolado (= testes/T14_policer.sh)
```

No terminal do nó R3-Policer: `bash /home/core/qsi/vnfs/policer/policer.sh ativar --local`. Sem o classificador do R2, tudo chega ao R3 como BE e só a classe 1:30 conta pacotes. Para ligar a cadeia toda de uma vez (firewall, classificador, policer e monitor, por esta ordem) e medir:

```bash
sudo bash /home/core/qsi/scripts/cadeia.sh ativar                  # R1 -> R2 -> R3 -> R4 (--motor scapy; --sem-monitor)
sudo bash /home/core/qsi/traffic/run.sh -t 30 --etiqueta cadeia --monitor   # sonda EF em poucos ms, BE bem acima
sudo bash /home/core/qsi/scripts/cadeia.sh estado                  # estado e contadores das 4 VNFs (código 0 se todas ativas)
sudo bash /home/core/qsi/scripts/cadeia.sh desativar               # R4 -> R3 -> R2 -> R1
```

O policer também se perde com o Stop da sessão, e o `baseline.sh` recusa correr com ele ativo.

### VNF Monitorização no R4 (passo 14)

O R4 é o último router antes do gargalo. A VNF tem duas partes, as duas dentro do R4:

- **Regras de contagem** na tabela mangle (cadeia `QOS_MON`, ligada à FORWARD por um salto): por interface de saída (eth1 para o Servidor, eth0 para os PCs), DSCP 46 → EF, 34 → AF41, o resto → BE, com alvo `RETURN`. Não alteram os pacotes; mostram que as marcas do R2 chegam ao fim da cadeia.
- **Exporter Prometheus** (`exporter.py`, só biblioteca padrão) em `0.0.0.0:9100` dentro do R4, em background (pidfile `/tmp/qsi-mon/exporter.pid`).

O Prometheus corre na VM e não chega ao R4 sozinho. O `monitor.sh ativar` (modo VM) arranca por isso um **proxy na VM** em `0.0.0.0:9101`, que vai buscar as métricas ao R4 por `vcmd` a cada pedido e as devolve iguais. A topologia não muda (sem rede de controlo do CORE). O Prometheus do passo 14b faz scrape de `127.0.0.1:9101`.

| Métrica | Labels | Origem |
|---|---|---|
| `qos_iface_{bytes,packets,errors,drops}_total` | `iface`, `dir` (rx/tx) | `/proc/net/dev` do R4 |
| `qos_qdisc_{sent_bytes,sent_packets,dropped,overlimits,requeues}_total`, `qos_qdisc_backlog_{bytes,packets}` | `iface`, `kind`, `handle`, `parent` | `tc -s qdisc` do R4 |
| `qos_tbf_{sent_bytes,sent_packets,dropped,overlimits}_total`, `qos_tbf_backlog_{bytes,packets}`, `qos_tbf_rate_bits_per_second` | `iface` | tbf do gargalo (raiz da eth1) |
| `qos_class_{bytes,packets}_total`, `qos_class_rules` | `class` (EF/AF41/BE), `oif` | regras `QOS_MON` (bytes IP, antes do tbf) |
| `qos_exporter_up`, `qos_exporter_source_up`, `qos_exporter_info`, `qos_exporter_scrapes_total`, `qos_exporter_scrape_duration_seconds`, `qos_exporter_start_time_seconds` | `source`, `node`, `version` | o próprio exporter |

As métricas do R3 (classes htb, police) não estão aqui, porque o exporter corre no R4: ver `vnfs/policer/estado.sh`. Num terminal da VM, fora dos nós:

```bash
sudo bash /home/core/qsi/vnfs/monitor/ativar.sh                    # regras + exporter + proxy (idempotente; contadores a zero)
python3 /home/core/qsi/vnfs/monitor/exporter.py obter --url http://127.0.0.1:9101/metrics   # pelo proxy (ou curl)
sudo vcmd -c /tmp/pycore.<N>/R4-Monitor -- python3 /home/core/qsi/vnfs/monitor/exporter.py obter   # direto no R4
sudo bash /home/core/qsi/vnfs/monitor/estado.sh                    # regras com contadores, processo, amostra; código 3 se inativa
sudo bash /home/core/qsi/vnfs/monitor/monitor.sh recolher -t 60    # CSV em experiments/monitor/<data>/ (-i 1, -o DIR)
sudo bash /home/core/qsi/traffic/run.sh -t 30 --monitor            # séries do R4 em <pasta do run>/monitor/
sudo bash /home/core/qsi/vnfs/monitor/desativar.sh                 # pára o proxy e o exporter, apaga as regras
sudo bash /home/core/qsi/vnfs/monitor/teste.sh                     # teste isolado (= testes/T15_monitor.sh)
```

No terminal do nó R4-Monitor: `bash /home/core/qsi/vnfs/monitor/monitor.sh ativar --local` (sem proxy). O `coletor.py` grava `metricas.csv` (formato longo: `t_s,t_unix,metrica,labels,valor`), `debito.csv` (Mbit/s por classe na eth1, tx da eth1, descartes e fila do tbf em cada intervalo) e `resumo.txt`. O monitor só conta, por isso o `baseline.sh` aceita-o (fica registado como aviso no `meta.txt`). Como as outras VNFs, perde-se com o Stop da sessão; depois de um novo Start, voltar a correr `ativar` (o proxy fica preso à sessão antiga). Se as regras falharem por falta de módulo: `sudo modprobe xt_dscp xt_comment` na VM.

### Painel ao vivo: Prometheus + Grafana (passo 14b)

Na VM, fora dos nós, com a sessão em Start. Na primeira vez é preciso instalar o Docker (com Internet): `sudo apt-get install -y docker.io docker-compose`.

```bash
sudo bash /home/core/qsi/monitoring/monitoring.sh ativar       # exporter da cadeia (9102) + Prometheus (9090) + Grafana (3000)
sudo bash /home/core/qsi/traffic/run.sh -t 300                 # tráfego e sondas (o painel lê-as ao vivo)
sudo bash /home/core/qsi/scripts/cadeia.sh ativar              # a meio: liga a cadeia e vê-se o RTT do EF a cair
sudo bash /home/core/qsi/monitoring/monitoring.sh estado
sudo bash /home/core/qsi/monitoring/monitoring.sh desativar    # --apagar-dados apaga também o histórico
```

Abrir `http://localhost:3000` no browser da VM (sem login). O painel "QSI-TP3 — QoS na cadeia de VNFs" tem 6 gráficos: estado das VNFs, RTT p50 por classe, débito por classe (R3) e total no gargalo, descartes, filas e perda das sondas. O exporter da cadeia (`monitoring/exporter_cadeia.py`) lê os nós por `vcmd` a cada scrape; o exporter do R4 (9101) sobe com `cadeia.sh ativar` ou `monitor.sh ativar`. Para o vídeo: começar sem a cadeia (RTT de todas as classes ~100 ms) e ligá-la a meio do `run.sh`.

### Experiência antes/depois: sem QoS vs cadeia completa (passo 18)

Com a sessão em Start (~40 s para o OSPF, `check_connectivity.sh` sem falhas), num terminal da VM fora dos nós:

```bash
sudo bash /home/core/qsi/scripts/experiencia_qos.sh --rapido     # ensaio: 1 x 20 s (~1 min)
sudo bash /home/core/qsi/scripts/experiencia_qos.sh              # 3 x 60 s, pausa 15 s (~5 min), como a baseline
sudo bash /home/core/qsi/scripts/experiencia_qos.sh --baseline /home/core/qsi/experiments/baseline/<data>
sudo bash /home/core/qsi/scripts/experiencia_qos.sh --manter     # deixa a cadeia ativa no fim
sudo bash /home/core/qsi/scripts/baseline.sh --agressivo         # cenário agressivo: vídeo 7 Mbit/s, 2 fluxos bulk...
sudo bash /home/core/qsi/scripts/experiencia_qos.sh --agressivo  # ...e o mesmo com QoS (compara com a baseline agressiva)
python3 /home/core/qsi/scripts/comparar_qos.py <baseline> <qos>  # refazer só a tabela
```

O `experiencia_qos.sh` é um atalho para `baseline.sh --com-qos`: a experiência é a mesma da baseline (mesmo código, cargas, portas, sondas, duração e pausas), mas ativa a cadeia R1 → R2 → R3 → R4 (`cadeia.sh ativar` e `estado`), corre o `run.sh` com `--monitor` e grava o `tc -s` do R3 e o tbf do R4 depois de cada repetição. No fim desativa a cadeia (também em erro ou Ctrl-C) e compara com a baseline mais recente do mesmo cenário em `experiments/baseline/` (as `_rapido` são ignoradas). Tudo fica em `experiments/qos/<data>/`; a comparação fica em `comparacao/`:

- `tabela.md`: por métrica e classe, baseline (média ± desvio) vs QoS, variação, limite da proposta e se cada experiência o cumpre, mais os descartes do tbf do R4, do police e das classes do R3 e os bytes por classe do monitor. Pronta a colar no relatório.
- os CSV e os 6 gráficos do `analisar.py --comparar`, lado a lado.

### Relatório final (passo 22)

Na raiz do repositório, com o [Typst](https://typst.app) instalado (Windows ou VM):

```bash
typst compile relatorio/relatorio.typ        # gera relatorio/relatorio.pdf
```

Os gráficos do relatório são cópias de `experiments/qos/20261216_181241/comparacao/*.png` em `relatorio/img/res_*.png`; se a experiência for repetida, copiar os novos PNG para esses nomes e atualizar os números do texto. O link do vídeo já está no relatório; confirmar que o PDF continua com 10 a 15 páginas. Cópia do PDF em `docs/relatorio.pdf`.

### Testes no CORE

Com a sessão em Start (~40 s), num terminal da VM fora dos nós:

```bash
sudo bash /home/core/qsi/testes/correr_todos.sh            # T01..T15 (~14 min)
sudo bash /home/core/qsi/testes/correr_todos.sh T12        # só a firewall do R1 (passo 11)
sudo bash /home/core/qsi/testes/correr_todos.sh T13        # só o classificador do R2 (passo 12)
sudo bash /home/core/qsi/testes/correr_todos.sh T14        # só o policer do R3, com a cadeia R1+R2+R3 (passo 13)
sudo bash /home/core/qsi/testes/correr_todos.sh T15        # só o monitor do R4, com a cadeia completa (passos 14-15)
sudo bash /home/core/qsi/testes/correr_todos.sh T02 T05    # só alguns
```

Cada teste mostra `[OK]`/`[FALHA]` por verificação e termina com `RESULTADO TXX: PASSOU` ou `FALHOU (motivo)`. Tudo fica em `experiments/testes/<data>/`, com o resumo em `RESUMO.txt`. A lista dos testes e os critérios estão em [`testes/README.md`](testes/README.md). Para reportar, basta fazer commit dessa pasta.

## Agente `tp3-executor`

Agente do Claude Code definido em [`.claude/agents/tp3-executor.md`](.claude/agents/tp3-executor.md). Lê o `ESTADO.md`, escolhe o próximo passo que pode fazer no repositório, implementa-o e atualiza o `ESTADO.md` e este README. Os passos marcados `VM` (executar no CORE) ficam para o grupo, porque o agente não corre o CORE. Para o usar, peça ao Claude Code algo como "usa o agente tp3-executor para avançar o próximo passo".
