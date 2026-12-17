// Relatório final — TP3 QoSI (passo 22), no formato LNCS (relatorio/lncs.typ)
// Compilar, dentro desta pasta:  typst compile relatorio.typ   (gera relatorio.pdf)
// Imagens em img/: res_*.png são cópias de experiments/qos/20261216_181241/comparacao/*.png;
// grafana_*.jpg são capturas do painel Grafana durante a gravação do vídeo (17/12/2026).

#import "lncs.typ": lncs, referencias

#let pendente(corpo) = block(
  width: 100%, fill: rgb("#fff4d6"), stroke: 1pt + rgb("#d98a2b"), inset: 5pt,
  text(weight: "bold", size: 9pt, corpo),
)

#show: lncs.with(
  titulo: [Implementação de Mecanismos de QoS \ usando VNFs no CORE],
  titulo-curto: [QoS com VNFs no CORE],
  autores: (
    (nome: "Gonçalo Freitas", numero: "pg65413"),
    (nome: "Vasco Gonçalves", numero: "pg64040"),
  ),
  instituicao: [Universidade do Minho, Qualidade de Serviço na Internet, 2026/2027],
  resumo: [Este relatório descreve a implementação e a avaliação de uma cadeia de quatro funções de
    rede virtualizadas (VNFs) que aplica qualidade de serviço (QoS) a tráfego de voz, vídeo e
    transferência de dados que partilha um gargalo de 10~Mbit/s, numa rede emulada no CORE. A cadeia
    cobre os cinco aspetos de QoS propostos: controlo de acesso (`iptables`), classificação DSCP pelo
    destino (Python com NFQUEUE), policiamento por token bucket e escalonamento por prioridades
    (`tc htb`) e monitorização (exporter Prometheus, com Prometheus e Grafana em Docker). Em três
    repetições de 60~s com a mesma carga, a cadeia reduziu a mediana do RTT da classe EF de 99,35~ms
    para 0,42~ms e o jitter do VoIP de 2,40~ms para 0,22~ms, eliminou a perda do vídeo (0,37~% → 0~%) e
    os descartes no gargalo (188 → 0 por repetição). O custo recai sobre o tráfego best-effort, cujo
    débito desceu 17~%.],
  palavras-chave: ([QoS], [DiffServ], [NFV], [CORE], [Prometheus], [Grafana]),
)

= Introdução

== Enquadramento

Na Internet, o serviço por omissão é _best-effort_: todos os pacotes partilham as mesmas filas e,
quando um link congestiona, a latência, o jitter e a perda aumentam para todos os fluxos. As aplicações
interativas, como a voz sobre IP (VoIP), são as mais afetadas. A recomendação ITU-T G.114 indica
150~ms como limite de atraso num sentido para uma conversação sem degradação percetível [6]. A
arquitetura de Serviços Diferenciados (DiffServ) [1] resolve o problema por agregação: os pacotes são
classificados e marcados na fronteira da rede com um código no campo DS do cabeçalho IP (DSCP) [2], e
cada nó interior aplica a cada classe um comportamento de encaminhamento (_per-hop behavior_, PHB). O
PHB _Expedited Forwarding_ (EF, DSCP 46) [3] destina-se a tráfego de baixa latência e baixo jitter; o
grupo _Assured Forwarding_ (AF) [4] dá garantias de débito com várias precedências de descarte.

A virtualização de funções de rede (NFV) [5] propõe que funções tradicionalmente em equipamento
dedicado (firewalls, classificadores, _shapers_, sondas) corram em software sobre hardware genérico,
encadeadas numa cadeia de serviço. Este trabalho junta as duas ideias: implementa os mecanismos de QoS
como VNFs em cadeia, numa rede emulada no CORE [7], e mede o efeito de cada uma.

== Objetivos e contributos

O objetivo é construir uma cadeia de VNFs que proteja duas classes sensíveis (VoIP e vídeo) de uma
transferência de dados em massa (_bulk_) que satura o gargalo, e que bloqueie um cliente não
autorizado. Os contributos são:

+ uma cadeia de quatro VNFs, uma por nó (R1 a R4), que cobre *os cinco aspetos de QoS* selecionados
  na proposta: controlo de acesso, classificação, policiamento, escalonamento e monitorização. O
  enunciado exige pelo menos a classificação, o policiamento e a monitorização e prevê um bónus para
  a cobertura dos cinco aspetos;
+ um gargalo de 10~Mbit/s validado nos dois sentidos, depois de se verificar que o limite do CORE
  7.5.2~só atua num sentido (@sec-gargalo);
+ uma medição do RTT por classe com sondas UDP próprias, porque o `ping` (ICMP) é sempre BE e não
  mede a latência do VoIP;
+ uma experiência antes/depois reprodutível (3 × 60~s, a mesma carga e o mesmo código nos dois
  casos), com uma bateria de 16 testes automáticos (T01–T16) corrida na VM;
+ um painel ao vivo em Grafana, alimentado pelo Prometheus, onde se vê o efeito de ligar a cadeia
  (@fig-grafana);
+ todo o código, os dados brutos e os gráficos num repositório público (@sec-repro).

O vídeo de demonstração está em #link("https://youtu.be/tPKFPJzVfrE")[`https://youtu.be/tPKFPJzVfrE`].

= Arquitetura e implementação <sec-arq>

== Ambiente e topologia

A rede é emulada no CORE 7.5.2 [7], numa máquina virtual Linux (kernel 5.15). Cada nó do CORE é um
_namespace_ de rede do Linux, com interfaces, tabelas de encaminhamento, `iptables` e qdiscs próprios,
mas que partilha o kernel com os outros nós. Uma VNF é, assim, um conjunto de regras e processos dentro
de um nó, sem hardware dedicado. A topologia (@fig-topo) liga quatro clientes a um servidor através de
quatro routers em cadeia, um por VNF, com encaminhamento por OSPFv2. Os ficheiros
`tp3_topologia.imn` e `tp3_topologia.xml` descrevem a mesma rede.

#let cor-vnf = rgb("#3b6ea8")
#let cor-host = rgb("#6b7280")
#let nodo(nome, papel, ips, cor) = box(
  stroke: 0.8pt + cor, fill: cor.lighten(88%), radius: 3pt, inset: (x: 4pt, y: 6pt),
  align(center, text(size: 8pt)[*#nome* \ #text(size: 7pt, fill: cor.darken(20%), papel) \ #text(size: 6.8pt, ips)]),
)
#let lig(r: "", forte: false) = align(center + horizon, stack(
  dir: ttb, spacing: 3pt,
  text(size: 6.5pt, fill: if forte { rgb("#c0392b") } else { black }, r),
  line(length: 100%, stroke: if forte { 2.2pt + rgb("#c0392b") } else { 0.9pt }),
  text(size: 6.5pt, " "),
))

#figure(
  grid(
    columns: (auto, 1fr, auto, 1fr, auto, 1fr, auto, 1fr, auto, 1fr, auto, 3fr, auto, 1fr, auto),
    align: horizon,
    nodo("Clientes", "10.0.1.0/24", [PC-VoIP .10 \ PC-Video .11 \ PC-Bulk .12 \ PC-Intruso .13], cor-host),    lig(), nodo("SW1", "switch", "", cor-host),
    lig(), nodo("R1", "Firewall", [.1.1 | .12.1], cor-vnf),
    lig(), nodo("R2", "Classifier", [.12.2 | .23.2], cor-vnf),
    lig(), nodo("R3", "Policer", [.23.3 | .34.3], cor-vnf),
    lig(), nodo("R4", "Monitor", [.34.4 | .2.1], cor-vnf),
    lig(forte: true), nodo("SW2", "switch", "", cor-host),
    lig(), nodo("Servidor", "10.0.2.10", [iperf3 5201–5203 \ eco 5211–5213], cor-host),
  ),
  caption: [Topologia e cadeia de VNFs (endereços em 10.0.0.0/16, ex. `.12.1` = 10.0.12.1; em cada
    router, eth0 | eth1). O link R4–SW2 (a vermelho) é o gargalo de 10~Mbit/s.],
) <fig-topo>


== Gargalo de 10~Mbit/s <sec-gargalo>

Sem congestionamento, a QoS não tem efeito mensurável. O gargalo fica no link R4–SW2, configurado no
CORE com 10~Mbit/s. O teste com `iperf3` mostrou que, no CORE 7.5.2, este limite é aplicado na
interface virtual do lado do host e só atua no sentido Servidor → clientes (9,61~Mbit/s); no sentido
clientes → Servidor, que é o do tráfego com QoS, o débito chegou a 654~Mbit/s. Por isso, o script
`scripts/bottleneck.sh` aplica um `tc tbf rate 10mbit burst 15k latency 100ms` na saída da eth1 do R4
depois de cada arranque da sessão. Com o tbf, os dois sentidos ficam a 9,52 e 9,61~Mbit/s (T02;
sem tbf, 1296~Mbit/s). O parâmetro `latency 100ms` dimensiona a fila do gargalo (cerca de 100~ms de
tráfego a 10~Mbit/s): uma fila grande o suficiente para que, sem QoS, a latência do VoIP piore de forma
visível. O RTT sem carga entre o PC-VoIP e o Servidor é de cerca de 0,45~ms.

O R3 molda o tráfego a 9,5~Mbit/s, ligeiramente abaixo do gargalo, para que a fila se forme no R3, onde
as prioridades são controladas, e não na fila única do tbf do R4.

== Classes de tráfego

A @tab-classes resume as classes. O tráfego é gerado com `iperf3` [11]. Para medir a latência de cada
classe, uma sonda UDP de eco envia 20~pacotes/s de 64~B para portas próprias no Servidor, que o
classificador marca com a classe que cada sonda representa.

#figure(
  table(
    columns: (auto, auto, auto, auto, 1.2fr, 1.6fr),
    stroke: 0.4pt + luma(170),
    inset: 4pt,
    table.header([*Classe*], [*Cliente*], [*Destino*], [*DSCP*], [*Perfil*], [*Requisito (proposta)*]),
    [VoIP], [10.0.1.10], [5201/udp], [EF (46)], [UDP 100~kbit/s, 160~B], [Latência ≤ 150~ms [6], jitter ≤ 30~ms, perda ≤ 1~%],
    [Vídeo], [10.0.1.11], [5202/udp], [AF41 (34)], [UDP 5~Mbit/s, 1200~B], [Débito ≈ 5~Mbit/s, perda ≤ 1~%],
    [Bulk], [10.0.1.12], [5203/tcp], [BE (0)], [TCP sem limite], [Usa a capacidade restante],
    [Sondas], [os 3 PCs], [5211/5212/5213 udp], [EF/AF41/BE], [UDP 20 pkt/s, 64~B], [Medem o RTT de cada classe],
    [Intruso], [10.0.1.13], [22, 80, 5201–5203…], [—], [Ligações e rajadas], [Bloqueado no R1],
  ),
  caption: [Classes de tráfego, marcação e requisitos. Os IPs dos clientes servem só para gerar o
    tráfego e para o controlo de acesso; a classificação usa o destino.],
) <tab-classes>

== Cadeia de VNFs e aspetos de QoS

A cadeia é PCs → SW1 → R1-Firewall → R2-Classifier → R3-Policer → R4-Monitor → SW2 → Servidor
(@tab-vnf). O enunciado e os slides da UC sugerem o classificador antes do controlo de acesso; o
grupo optou pela ordem inversa, para que o tráfego não autorizado seja descartado à entrada e não consuma recursos das VNFs
seguintes. Esta escolha é especialmente relevante aqui, porque o classificador corre em espaço de
utilizador (@sec-classif) e é a VNF mais cara por pacote. O R3 junta policiamento e escalonamento
porque ambos atuam na mesma qdisc de saída.

#figure(
  table(
    columns: (1fr, auto, 1.6fr, 1.2fr),
    stroke: 0.4pt + luma(170),
    inset: 4pt,
    table.header([*Aspeto de QoS*], [*VNF (nó)*], [*O que faz*], [*Ferramenta*]),
    [1. Controlo de acesso], [Firewall (R1)], [Aceita só os serviços autorizados dos PCs legítimos; descarta e conta o tráfego do intruso], [`iptables` (filter, conntrack, limit) [9]],
    [2. Classificação], [Classifier (R2)], [Marca o DSCP pelo serviço de destino], [Python, NetfilterQueue, Scapy [10]],
    [3. Policiamento], [Policer (R3)], [Token bucket que corta o vídeo acima de 5~Mbit/s], [`tc` `police` [8]],
    [4. Escalonamento], [Policer (R3)], [Shaper a 9,5~Mbit/s com prioridade EF > AF41 > BE], [`tc htb` e filtros `u32` [8]],
    [5. Monitorização], [Monitor (R4)], [Bytes por classe, estado do gargalo e das interfaces], [`iptables` (contagem), exporter Prometheus [12]],
  ),
  caption: [Os cinco aspetos de QoS implementados e a VNF que os aplica.],
) <tab-vnf>

== VNF 1 — Controlo de acesso (R1)

O controlo de acesso olha para o emissor. As regras ficam em três cadeias próprias da tabela filter
(`QOS_FW`, `QOS_FW_INTRUSO` e `QOS_FW_SERV`), ligadas à FORWARD por um único salto; a política da
FORWARD não muda, por isso desativar a VNF repõe a tabela como estava. A `QOS_FW` aceita primeiro as
respostas (`ESTABLISHED,RELATED`), envia o tráfego de 10.0.1.13 para a `QOS_FW_INTRUSO` e o dos três PCs
legítimos para o Servidor para a `QOS_FW_SERV`, e descarta (com `LOG` limitado) tudo o resto. A
`QOS_FW_SERV` aceita apenas ligações novas para 5201/udp+tcp, 5202/udp+tcp, 5203/tcp e 5211–5213/udp, e
os `echo-request` até 10/s (rajada de 20). A `QOS_FW_INTRUSO` conta as tentativas por serviço (22/tcp,
80/tcp, 5201–5203, sondas, ICMP), regista-as e descarta-as.

O `iperf3` abre sempre um canal de controlo TCP na porta do teste, mesmo nos testes UDP; por isso
5201/tcp e 5202/tcp têm de ser aceites. O `echo-request` fica de fora da regra de estado: o conntrack
junta os pings da mesma sessão numa ligação ESTABLISHED, e o limite de 10/s deixaria de atuar. As
regras sem alvo da cadeia do intruso só contam pacotes, o que permite saber que serviços ele tentou
usar.

== VNF 2 — Classificação (R2) <sec-classif>

O R2 marca o DSCP pelo serviço de destino (IP, protocolo e porta), porque na Internet é o serviço que
define a classe, e não o endereço de quem envia. Seguindo a sugestão do enunciado e do docente
(Python com Scapy), a classificação corre num programa Python no caminho dos pacotes: uma regra
`iptables -t mangle -A FORWARD -i eth0 -j NFQUEUE --queue-num 0 --queue-bypass` entrega cada pacote
vindo do R1 ao `classifier.py`, através da biblioteca NetfilterQueue [10].

Uma tabela associa cada par (protocolo, porta de destino) no Servidor a uma classe (5201/udp e
5211/udp → EF, 5202/udp e 5212/udp → AF41, 5203/tcp e 5213/udp → BE), e tudo o resto é BE; o DSCP
correspondente (46, 34 ou 0) é escrito no byte ToS.

O programa preserva os dois bits de ECN, recalcula o checksum do cabeçalho IP e corrige pacotes que
chegam já marcados, para que um cliente não se possa atribuir prioridade a si próprio (fronteira de
confiança do DiffServ [1]). Cada pacote é sempre aceite, mesmo em caso de erro, e o `--queue-bypass`
deixa o tráfego passar sem marca se o processo parar. Há dois motores com o mesmo resultado: `bytes`
(lê e escreve os campos diretamente, usado nas experiências) e `scapy` (mais legível, usado para
comparar a sobrecarga, @sec-res).

== VNF 3 — Policiamento e escalonamento (R3)

O R3 lê apenas o DSCP; nunca olha para IPs. Na saída da eth1 há um `htb` a 9,5~Mbit/s com três classes
e filtros `u32` sobre o campo DS (a máscara `0xfc` ignora os bits de ECN):

```
tc qdisc add dev eth1 root handle 1: htb default 30
tc class add dev eth1 parent 1:   classid 1:1  htb rate 9500kbit ceil 9500kbit
tc class add dev eth1 parent 1:1 classid 1:10 htb rate 1mbit    ceil 9500kbit prio 0  # EF
tc class add dev eth1 parent 1:1 classid 1:20 htb rate 5300kbit ceil 9500kbit prio 1  # AF41
tc class add dev eth1 parent 1:1 classid 1:30 htb rate 3200kbit ceil 9500kbit prio 2  # BE
# folhas pfifo de 20, 40 e 30 pacotes; filtros u32 sobre o campo DS:
tc filter add dev eth1 parent 1: prio 1 u32 match ip dsfield 0xc0 0xc0 flowid 1:10  # OSPF
tc filter add dev eth1 parent 1: prio 2 u32 match ip dsfield 0xb8 0xfc flowid 1:10  # EF
tc filter add dev eth1 parent 1: prio 3 u32 match ip dsfield 0x88 0xfc \
   police rate 5300kbit burst 30k drop flowid 1:20                                # AF41
```

Três escolhas merecem justificação. (i) O policer do vídeo está a 5300~kbit/s e não a 5~Mbit/s porque
o `tc` conta o pacote inteiro: 1200~B de dados do `iperf3` ocupam 1242~B no fio (+3,5~%), e um
policer a 5~Mbit/s descartaria cerca de 3~% do vídeo legítimo, acima do limite de 1~% da proposta.
(ii) A folha BE é um `pfifo` e não um `fq_codel`, porque este serviria primeiro os fluxos esparsos e
daria à sonda BE quase o mesmo RTT da EF, misturando gestão ativa de filas com prioridades na
comparação. (iii) O tráfego CS6/CS7 (OSPF) vai para a classe EF, para que os _hellos_ entre R3 e R4
não se percam quando a fila BE enche.

== VNF 4 — Monitorização (R4)

O R4 é o último router antes do gargalo. A VNF tem duas partes. A primeira são regras de contagem na
tabela mangle (cadeia `QOS_MON`), uma por interface de saída e classe
(`-o eth1 -m dscp --dscp 46 -j RETURN`, …), que não alteram os pacotes mas mostram que as marcas do R2
chegam ao fim da cadeia. A segunda é um exporter em Python, só com a biblioteca padrão, que serve em
`:9100/metrics`, no formato de texto do Prometheus [12], 27 famílias de métricas: contadores das
interfaces (`/proc/net/dev`), estado de todas as qdiscs e, em particular, do tbf do gargalo
(`tc -s qdisc`), e bytes e pacotes por classe.

O Prometheus e o Grafana correm em Docker na VM, fora dos nós (`monitoring/docker-compose.yml`, com
`network_mode: host`). Um proxy na VM (porta 9101) obtém as métricas do R4 por `vcmd` a cada pedido;
assim não foi preciso alterar a topologia com a rede de controlo do CORE. Um segundo exporter na VM
(`monitoring/exporter_cadeia.py`, porta 9102) recolhe, também por `vcmd`, o estado do classificador do
R2, as classes, filas e descartes do `htb` e do `police` do R3, o tbf do gargalo e o RTT de cada sonda
no último segundo (escrito pela própria sonda). O Prometheus lê os dois exporters de 3 em 3~s e o
Grafana mostra seis painéis: estado das VNFs, RTT por classe, débito por classe, descartes, filas e
perda. A @fig-grafana mostra o painel durante a gravação do vídeo: a mesma carga corre primeiro sem e
depois com a cadeia. Para as experiências, um coletor grava as séries em CSV.

#figure(
  grid(columns: 2, column-gutter: 4pt,
    image("img/grafana_rtt.jpg", width: 100%),
    image("img/grafana_debito.jpg", width: 100%),
  ),
  caption: [Painel Grafana com a mesma carga sem a cadeia (23:23) e com ela (23:24). Esquerda: RTT p50
    (escala log.); EF (verde) e AF41 (azul) descem de ~100 para < 1~ms. Direita: débito por classe no R3
    e total no gargalo (tracejado).],
) <fig-grafana>

== Percurso de um pacote na cadeia

Um pacote de VoIP para 10.0.2.10:5201/udp é aceite no R1 (serviço autorizado), marcado EF (46) no R2,
colocado pelo filtro `dsfield 0xb8/0xfc` na classe 1:10 do R3, servida primeiro, e contado na `QOS_MON`
do R4 antes do tbf, que quase não tem fila porque o R3 lhe entrega no máximo 9,5~Mbit/s. Um pacote do
_bulk_ faz o mesmo percurso, mas é marcado BE e espera na fila da classe 1:30; um pacote do intruso é
descartado no R1 e não chega a consumir recursos do classificador.

== Orquestração

Cada VNF tem um script idempotente com as ações `ativar`, `desativar` e `estado`, que corre no nó certo
através do `vcmd` do CORE. O `scripts/cadeia.sh` liga as quatro VNFs pela ordem R1 → R4, desfaz as já
ativadas se uma falhar e desliga-as pela ordem inversa: uma alternativa leve a uma plataforma de
orquestração NFV, suficiente para ativar ou isolar cada VNF numa experiência.

== Alterações face à proposta

A proposta descrevia a classificação "por IP de origem, porta e protocolo" com o alvo `DSCP` do
`iptables`. Em acordo com o docente, a classificação passou a ser feita pelo destino (o intruso
continua a ser identificado pela origem, no R1) e em Python no caminho dos pacotes; o alvo `DSCP`
ficou apenas como referência de desempenho. A monitorização usa o Prometheus e o Grafana em Docker,
como previsto, mas a amostragem por fluxo com sFlow não foi implementada (@sec-concl). As medições de RTT usam as sondas por classe em vez do `ping`.

= Metodologia experimental <sec-metodo>

== Geração de tráfego e medição

O `traffic/run.sh`, executado na VM, arranca no Servidor os servidores `iperf3` (um por porta) e o eco
das sondas, inicia o _bulk_ 5~s antes das restantes classes, para encher a fila, e lança depois em
simultâneo o VoIP, o vídeo e as três sondas durante o tempo de medição; o _bulk_ termina 2~s depois.
São recolhidos: o JSON do `iperf3` (débito, jitter e perda nos fluxos UDP, débito e retransmissões no
TCP); por sonda, o RTT de cada pacote (medido no próprio PC, sem necessidade de relógios
sincronizados), com percentis p50/p95/p99, jitter (média de |RTT#sub[i] − RTT#sub[i−1]|) e perda; os
contadores do tbf do R4 e do `htb`/`police` do R3 (`tc -s`); e as métricas do monitor do R4. O
`analysis/analisar.py` converte tudo em CSV e gráficos.

== Procedimento

Foram comparadas duas configurações, com o mesmo script e a mesma carga (VoIP 100~kbit/s, vídeo
5~Mbit/s, um fluxo TCP _bulk_ e as três sondas):

- *Baseline (sem QoS)* — `scripts/baseline.sh`: gargalo ativo, nenhuma VNF. O script confirma que R1,
  R2 e R3 não têm regras de QoS e aborta (código 3) se houver alguma.
- *QoS (cadeia completa)* — `scripts/experiencia_qos.sh` (atalho para `baseline.sh --com-qos`): ativa
  as quatro VNFs, confirma-as, corre exatamente o mesmo ciclo e desativa a cadeia no fim, mesmo em caso
  de erro.

Cada configuração teve 3 repetições de 60~s, com 15~s de pausa. Os valores apresentados são a média e
o desvio-padrão amostral entre repetições. A baseline correu a 06/12/2026 e a experiência com QoS a
16/12/2026, com as mesmas versões do sistema e das ferramentas (kernel 5.15.0-139, `iperf3` 3.7, Python 3.8.10, `iproute2` ss200127). O
script `scripts/comparar_qos.py` gera a tabela comparativa com os limites da proposta.

== Testes funcionais

Para além das experiências, a bateria `testes/` tem um script por teste (T01–T16), cada um com
critérios numéricos de aceitação definidos antes da execução, e um `correr_todos.sh` que grava um
resumo. Os T01–T11 validam o ambiente (conectividade, gargalo, geradores, sondas, baseline e análise);
os T12–T15 validam cada VNF isoladamente e a cadeia completa, e o T16 valida o Prometheus e o Grafana. Todos os resultados estão em
`experiments/testes/`.

== Reprodutibilidade <sec-repro>

Todo o código, a topologia, os dados brutos e os gráficos estão no repositório
#link("https://github.com/Flakes139/QSI-TP3")[`https://github.com/Flakes139/QSI-TP3`]. O ficheiro
`README.md` descreve cada script e o `ESTADO.md` regista as decisões e o histórico. Os parâmetros
(IPs, portas, taxas, durações) estão no topo de cada script. Para reproduzir, numa VM com CORE 7.5.2,
`iperf3`, Python 3 com `NetfilterQueue` e `scapy`, e `matplotlib` para os gráficos:

```bash
sudo bash scripts/bottleneck.sh && sudo bash scripts/check_connectivity.sh   # após o Start no CORE
sudo bash testes/correr_todos.sh                                    # T01..T16 (~16 min)
sudo bash scripts/baseline.sh && sudo bash scripts/experiencia_qos.sh   # antes/depois, 3 x 60 s
sudo bash scripts/cadeia.sh ativar | estado | desativar             # cadeia à mão
sudo bash monitoring/monitoring.sh ativar                           # Grafana em http://localhost:3000
```

Os resultados deste relatório estão em `experiments/baseline/20261206_001357/`,
`experiments/qos/20261216_181241/` (com `comparacao/tabela.md`) e `experiments/testes/`.

O vídeo de demonstração (cadeia desligada e ligada, com o painel Grafana) está em
#link("https://youtu.be/tPKFPJzVfrE")[`https://youtu.be/tPKFPJzVfrE`].

= Resultados <sec-res>

== Baseline sem QoS

Sem VNFs, o R2 não marca os pacotes e todo o tráfego partilha a fila do tbf do R4. As três sondas têm
o mesmo RTT (p50 ≈ 99,3~ms, p95 ≈ 110,6~ms), contra cerca de 0,45~ms sem carga: o _bulk_ mantém a
fila do gargalo cheia, e a latência de 100~ms do tbf passa a ser a latência de todos. O tbf descartou
188 ± 8 pacotes por repetição, a perda do vídeo foi de 0,37~% e a do VoIP de 0,02~%. Mesmo assim,
todos os limites da proposta são cumpridos, porque a fila do tbf limita o atraso a cerca de 100~ms.

== Cadeia completa vs. baseline

A @tab-res resume as métricas principais; a tabela completa está em `comparacao/tabela.md`.

#figure(
  table(
    columns: (auto, auto, auto, auto, auto, auto),
    stroke: 0.4pt + luma(170),
    inset: 3.5pt,
    align: (left, left, right, right, center, left),
    table.header([*Classe*], [*Métrica*], [*Baseline*], [*QoS*], [*Variação*], [*Limite (cumpre base/QoS)*]),
    [VoIP (EF)], [Jitter (ms)], [2,40 ± 0,49], [0,22 ± 0,24], [÷ 11], [≤ 30~ms (sim/sim)],
    [VoIP (EF)], [Perda (%)], [0,02 ± 0,02], [0,00 ± 0,00], [−100~%], [≤ 1~% (sim/sim)],
    [Sonda EF], [RTT p50 (ms)], [99,35 ± 1,38], [0,42 ± 0,06], [÷ 234], [],
    [Sonda EF], [RTT p95 (ms)], [110,65 ± 0,14], [2,27 ± 0,61], [÷ 49], [≤ 150~ms (sim/sim)],
    [Vídeo (AF41)], [Débito (Mbit/s)], [5,000 ± 0,000], [5,000 ± 0,000], [≈ 0~%], [≥ 4,75 (sim/sim)],
    [Vídeo (AF41)], [Perda (%)], [0,37 ± 0,04], [0,00 ± 0,00], [÷ 348], [≤ 1~% (sim/sim)],
    [Sonda AF41], [RTT p50 (ms)], [99,27 ± 1,40], [0,61 ± 0,21], [÷ 163], [],
    [Sonda AF41], [RTT p95 (ms)], [110,62 ± 0,11], [31,49 ± 4,56], [−72~%], [],
    [Bulk (BE)], [Débito (Mbit/s)], [4,998 ± 0,001], [4,132 ± 0,041], [−17~%], [],
    [Sonda BE], [RTT p50 (ms)], [99,36 ± 1,33], [78,13 ± 0,80], [−21~%], [],
    [Sonda BE], [Perda (%)], [0,00 ± 0,00], [1,14 ± 0,24], [de 0], [],
  ),
  caption: [Baseline (sem QoS) vs. cadeia completa: média ± desvio-padrão em 3 repetições de 60~s.
    "÷ _n_" indica uma redução de _n_ vezes. O limite de 150~ms da G.114 é de um sentido e é comparado
    com o RTT (ida e volta), o que é conservador. O débito do _bulk_ inclui os 5~s iniciais e os 2~s
    finais em que corre sozinho.],
) <tab-res>

A @fig-percentis mostra os percentis do RTT por sonda. Com QoS, a mediana da sonda EF desce 234
vezes, para valores próximos do RTT sem carga, e o p95 fica em 2,3~ms. A sonda AF41 tem mediana de
0,61~ms, mas uma cauda mais longa (p95 de 31,5~ms). A sonda BE continua na ordem dos 100~ms: é a única
classe que espera na fila.

#figure(
  image("img/res_rtt_percentis.png", width: 92%),
  caption: [RTT p50/p95/p99 por sonda, baseline (azul) vs. QoS (laranja), em escala logarítmica; as
    barras de erro são o desvio-padrão entre repetições e a linha tracejada é o limite de 150~ms.],
) <fig-percentis>


A @fig-perda junta as métricas dos requisitos. Com QoS, a perda do VoIP e do vídeo passa a zero, o
jitter do VoIP desce de 2,4 para 0,2~ms e o RTT p95 da EF afasta-se muito do limite. Em sentido
contrário, o jitter das sondas AF41 e BE sobe (3,5 e 6,1~ms) e a sonda BE perde 1,14~% dos pacotes. O
VoIP e o vídeo mantêm o débito nominal nas duas configurações e o _bulk_ perde 17~% (@tab-res).

#figure(
  image("img/res_perda_jitter.png", width: 92%),
  caption: [Perda, jitter e RTT p95 por classe e por sonda (média ± desvio entre repetições), com os
    limites da proposta a tracejado.],
) <fig-perda>


As séries temporais por segundo (gráficos `rtt_tempo.png` e `debito_tempo.png` em `comparacao/`)
confirmam que estas médias representam um regime estável: com QoS, as sondas EF e AF41 mantêm-se
abaixo de 1~ms durante quase toda a medição, a sonda BE fica perto dos 80~ms, e o débito enviado pelo
_bulk_ desce de 4,46 para 3,66~Mbit/s (−18~%). O painel Grafana (@fig-grafana) mostra o mesmo ao vivo.

== Contadores das VNFs

Os contadores (@tab-contadores) explicam os resultados. Com QoS, o tbf do R4 deixa de descartar: o R3
entrega-lhe no máximo 9,5~Mbit/s, e a fila passa para o R3. Aí, as classes EF e AF41 quase não têm
descartes, e os 74 descartes por repetição concentram-se na fila BE. O police do AF41 não descartou
nenhum pacote, o que confirma que o vídeo de 5~Mbit/s cumpre o contrato de 5300~kbit/s. O monitor do
R4 contou, por repetição, 38,48~MB de AF41 (≈ 5,13~Mbit/s nos 60~s de medição, incluindo os
cabeçalhos IP e a sonda) e 0,99~MB de EF, coerentes com o tráfego gerado.

#figure(
  table(
    columns: (auto, auto, auto, auto),
    stroke: 0.4pt + luma(170),
    inset: 3.5pt,
    align: (left, left, right, right),
    table.header([*Onde*], [*Contador (por repetição)*], [*Baseline*], [*QoS*]),
    [R4 tbf (gargalo)], [Pacotes descartados], [188 ± 8], [0 ± 0],
    [R3 police AF41], [Pacotes descartados], [—], [0 ± 0],
    [R3 htb 1:10 EF], [Enviados / descartados], [—], [5929 / 0],
    [R3 htb 1:20 AF41], [Enviados / descartados], [—], [32 450 / 1 ± 1],
    [R3 htb 1:30 BE], [Enviados / descartados], [—], [25 252 / 74 ± 6],
    [Monitor R4 (eth1)], [Bytes IP EF / AF41 / BE (MB)], [—], [0,99 / 38,48 / 35,98],
  ),
  caption: [Contadores do gargalo e das VNFs (média ± desvio em 3 repetições). O monitor conta bytes IP
    antes do tbf, durante toda a repetição.],
) <tab-contadores>

== Testes funcionais e de cada VNF

Todos os testes passaram na VM (@tab-testes). Destacam-se o T12, que mostra o intruso bloqueado em
todos os serviços e os PCs legítimos bloqueados fora dos serviços autorizados, e o T14, que mostra o
policer em ação: com o vídeo a enviar 7~Mbit/s, o police descartou 1934 pacotes e o Servidor recebeu
5,14~Mbit/s. O T15 confirma a coerência do monitor: a razão entre os bytes transmitidos pela eth1 do R4
(`/proc/net/dev`) e a soma dos bytes por classe é de 1,011. O T16 confirma, já através do Prometheus,
o mesmo efeito da cadeia: RTT p50 da EF de 96,6~ms sem a cadeia e 0,34~ms com ela.

#figure(
  table(
    columns: (auto, 1fr, 2fr),
    stroke: 0.4pt + luma(170),
    inset: 3pt,
    table.header([*Teste*], [*O que verifica*], [*Resultado na VM (todos PASSOU)*]),
    [T01–T03], [Rede, gargalo, servidores], [61 verificações OK; gargalo 9,52 / 9,61~Mbit/s com tbf (1296 sem); 6 serviços à escuta],
    [T04–T07], [Cada classe e sondas sem carga], [VoIP 0,100, vídeo 5,00 (perda 0), _bulk_ 9,51~Mbit/s; sondas p50 0,37–0,43~ms],
    [T08], [Sondas com carga, sem QoS], [p50 99,4–99,7~ms nas 3 classes (sem diferenciação)],
    [T09–T11], [`run.sh`, baseline, análise], [Ficheiros completos; baseline aborta com VNF ativa; CSV e gráficos gerados],
    [T12], [Firewall (R1)], [Intruso: 0 tentativas passaram, 73 pacotes descartados; 22 e 80/tcp bloqueadas nos PCs legítimos; 100 pings a 100/s → 65~% descartados (limite 10/s)],
    [T13], [Classificador (R2)], [Marcas certas no R3 para cada serviço; pacotes pré-marcados corrigidos (ECN mantido); 0 erros],
    [T14], [Policer e escalonador (R3)], [Sonda EF p50 0,355~ms vs. BE 73,9~ms (208×); vídeo a 7~Mbit/s → 5,14~Mbit/s, 1934 descartes do police],
    [T15], [Monitor (R4) e cadeia], [AF41 12,83~MB (esperado 12,83), EF 0,33~MB; tx/soma = 1,011; proxy igual ao `vcmd`],
    [T16], [Prometheus e Grafana], [2 alvos UP; R2 e R3 ativos no painel; AF41 no R3 4,13~Mbit/s; RTT EF p50 96,6 → 0,34~ms; 6 painéis provisionados],
  ),
  caption: [Bateria de testes no CORE (T01–T11 a 02/12; T12 a 02/12; T13 e T14 a 06/12; T15 a 16/12; T16 a 17/12).],
) <tab-testes>

O T13 corre a mesma carga sem classificador e com os dois motores (pasta `20261206_004016`) e mede o
tempo gasto no Python por pacote. Sem classificador, a sonda EF tem p50/p95 de 0,34/0,57~ms; com o
motor `bytes` (47,4~µs por pacote em média, 100,9~µs no p95) fica em 0,34/0,46~ms, dentro da variação
entre execuções; com o `scapy` (326,0 e 572,8~µs por pacote, cerca de 7 vezes mais) passa para
0,70/1,91~ms. O tempo é medido dentro do Python e não inclui a passagem pelo kernel.

= Discussão <sec-disc>

== Interpretação

O resultado principal é a separação das classes. Na baseline, a QoS é igual para todos: a fila do tbf
enche e cada pacote espera cerca de 100~ms, seja de voz ou de dados. Com a cadeia, o classificador
marca os pacotes, o R3 serve primeiro a EF e depois a AF41, e a fila que sobra é a da classe BE. A EF
fica com um RTT próximo do RTT sem carga (0,42~ms contra 0,45~ms de referência), o que significa que
a fila deixou de existir para esta classe.

Duas observações pedem cautela. Primeiro, o p99 da sonda EF é de 10,9~ms, muito acima da mediana. Não
isolámos a causa; as hipóteses mais prováveis são atrasos pontuais do classificador em espaço de
utilizador (todos os pacotes passam pelo Python no R2) ou do escalonamento dos processos na VM, que
afetam todas as classes por igual. Segundo, a sonda AF41 tem um p95 de 31,5~ms. A classe AF41 recebe
o vídeo a cerca de 5,18~Mbit/s no fio, muito perto da sua taxa garantida de 5,3~Mbit/s; as rajadas do
gerador formam fila momentânea na folha `pfifo` da AF41, e a sonda, que partilha essa fila, apanha esse
atraso. Mesmo assim, a mediana da AF41 fica abaixo de 1~ms e o vídeo não perdeu pacotes.

A sonda BE ficou com RTT p50 de 78~ms, e não 100~ms, porque a fila BE do R3 tem 30 pacotes, que a
cerca de 4,3~Mbit/s demoram ≈ 85~ms a escoar: é o tamanho desta fila que define a latência da BE.

== Compromissos: prioridade e equidade

A prioridade não é gratuita. O _bulk_ perdeu 17~% do débito (5,00 → 4,13~Mbit/s) e a sonda BE passou
a ter 1,14~% de perda, porque os descartes se concentram agora na fila BE. Contribuem para esta
redução (i) o _shaper_ a 9,5~Mbit/s, que sacrifica cerca de 5~% da capacidade do gargalo para trazer a
fila para o R3, e (ii) o facto de o EF e o AF41 serem servidos primeiro sempre que têm pacotes. Por
uma estimativa simples (débitos do `iperf3` mais os cabeçalhos IP, TCP/UDP e Ethernet), o tráfego no
fio durante a medição passa de cerca de 10~Mbit/s na baseline para cerca de 9,2~Mbit/s com QoS. A
margem de 0,5~Mbit/s do _shaper_ explica, portanto, mais de metade dos ≈ 0,8~Mbit/s que o _bulk_
perde. É o
compromisso esperado no DiffServ: o serviço da classe EF melhora à custa do best-effort. Do ponto de
vista da equidade entre fluxos, a cadeia é deliberadamente desigual; o policer impede que essa
desigualdade se torne abuso, porque o vídeo nunca pode ultrapassar o seu contrato. No T14, com o vídeo
a 7~Mbit/s, o police cortou-o para 5,14~Mbit/s e protegeu a capacidade que sobra para a classe BE. Sem
ele, um vídeo mal comportado na classe AF41 roubaria débito ao _bulk_. Ou seja, o policiamento reduz o
débito de quem excede o contrato e melhora a equidade para as restantes classes.

Os parâmetros traduzem estes compromissos (fila BE maior: mais débito e mais latência no _bulk_;
policer mais apertado: menos cauda na AF41 e mais perda no vídeo; _shaper_ mais perto de 10~Mbit/s:
mais débito, com o risco de a fila voltar ao tbf). Não foram otimizados sistematicamente; resultam do
dimensionamento da @sec-arq e foram validados pelos testes T14 e T15.

== Limites da proposta e cenário de teste

Os limites da proposta são cumpridos nas duas configurações, porque o tbf com `latency 100ms` limita o
atraso na fila a cerca de 100~ms (abaixo dos 150~ms da G.114) e a perda do vídeo (0,37~%) fica abaixo
de 1~%. O ganho da QoS mede-se, assim, na latência e no jitter (cerca de duas ordens de grandeza), e
não na passagem de "não cumpre" a "cumpre". Num caminho real, com atraso de propagação ou mais tráfego
a competir, seria de esperar que a baseline ultrapassasse os limites; o cenário agressivo (vídeo a
7~Mbit/s e dois fluxos TCP, `--agressivo`) e o atraso de base com `netem` foram preparados mas não
corridos, pelo que isso não é demonstrado aqui.

== VNFs face a abordagens não virtualizadas, sobrecarga e escalabilidade

A implementação em software trouxe vantagens concretas. Cada VNF ativa-se e desativa-se por script em
menos de um segundo, sem tocar na topologia, o que tornou possível comparar a mesma carga com e sem
cada função e repetir as experiências em dias diferentes. A ordem da cadeia, o motor do classificador
e o contrato do policer são parâmetros, e toda a configuração está versionada e testada
automaticamente, o que num equipamento dedicado exigiria configurações específicas de cada
fabricante. A lógica de decisão é código comum, que pode ser substituído (por exemplo, por um
classificador treinado com os dados do monitor) sem mudar o resto da cadeia.

Há também custos. As funções no kernel (`iptables`, `tc`) têm sobrecarga desprezável a 10~Mbit/s, mas
o classificador passa cada pacote para espaço de utilizador. Com 47–57~µs por pacote no motor `bytes`,
um núcleo processaria da ordem de 20 000~pacotes/s; nas experiências passavam pelo R2 cerca de
1000~pacotes/s (≈ 5~% desse limite), e com o `scapy` (326–344~µs) o limite desceria para cerca de
3000~pacotes/s (estimativas que não incluem o custo do kernel nem da NFQUEUE). A solução escala mal em
três pontos: (i) uma só fila NFQUEUE e um só processo no classificador, que para débitos maiores teria
de ser distribuído por várias filas ou passado para o kernel (alvo `DSCP`, eBPF); (ii) a orquestração
por `vcmd` serve uma topologia fixa, sem várias instâncias, migração ou recuperação de falhas [5]; e
(iii) os exporters abrem um processo nos nós a cada recolha (≈ 0,1~s), adequado a intervalos de alguns
segundos mas não a muitos nós. Do lado positivo, o R3~só depende do DSCP, por isso a política de
escalonamento não cresce com o número de clientes.

== Problemas encontrados

Vários problemas, quase todos detetados ao testar na VM, mudaram o desenho: (i) o limite do CORE atua
num só sentido, o que obrigou ao tbf no R4 (@sec-gargalo); (ii) o `iperf3` usa um canal de controlo
TCP mesmo nos testes UDP, que a firewall tem de aceitar; (iii) o `ping` mede sempre a classe BE, daí
as sondas UDP por classe; (iv) o `tc` conta os cabeçalhos, por isso o policer foi dimensionado acima
do débito útil do vídeo; (v) os _hellos_ do OSPF emitidos pelo R3 poderiam ser descartados com a fila
BE cheia, por isso o tráfego CS6/CS7 vai para a classe EF; e (vi) em locale `pt_PT` o `ping -i 0.2`
falha, por isso os comandos nos nós correm com `LC_ALL=C`. A bateria de testes permitiu detetar e
corrigir estes casos de forma repetível.

== Limitações e ameaças à validade

*Emulação:* todos os nós partilham o CPU e o kernel da mesma VM, e as VNFs não estão isoladas como
estariam em máquinas ou contentores separados (o enunciado sugere o policer como contentor Docker; foi
implementado, como as outras VNFs, nos _namespaces_ do CORE, que isolam a pilha de rede mas não os
recursos). *Gargalo artificial:* o tbf no R4 não reproduz o comportamento de um link físico.
*Um cenário:* um caminho linear, um fluxo por classe e carga constante, sem `netem` nem falhas.
*Amostra pequena:* três repetições de 60~s, sem testes de significância, embora os desvios sejam
pequenos face às diferenças medidas. *Medição:* o RTT é comparado com um limite de um sentido (o que é
conservador), o débito do _bulk_ inclui os períodos em que corre sozinho, e a baseline e a experiência
com QoS correram em dias diferentes, com as mesmas versões do kernel e das ferramentas.

== Cumprimento do enunciado

A @tab-enunciado resume o que foi feito face ao que o enunciado pede em cada fase, incluindo o que
ficou por fazer.

#figure(
  table(
    columns: (auto, 1.4fr, auto, 1.6fr),
    stroke: 0.4pt + luma(170),
    inset: 3.5pt,
    table.header([*Fase*], [*Pedido*], [*Estado*], [*Onde / observações*]),
    [1], [Topologia no CORE, aspetos de QoS, ferramentas, plano], [Feito], [Proposta entregue; topologia `tp3_topologia`],
    [2], [VNFs de classificação, policiamento e monitorização (≥ 3 aspetos)], [Feito (5 aspetos)], [`vnfs/firewall`, `classifier`, `policer`, `monitor`; T12–T16],
    [2], [Encadeamento e orquestração das VNFs], [Feito], [`scripts/cadeia.sh`; cadeia testada no T15],
    [2], [Policer como contentor Docker], [Não feito], [Policer em `tc` dentro do nó do CORE (_namespace_)],
    [2], [Monitorização com Prometheus/Grafana ou sFlow], [Feito], [Prometheus e Grafana em Docker (`monitoring/`), 2 exporters, T16; sem sFlow],
    [3], [Integração e testes com tráfego realista, antes/depois], [Feito], [Baseline vs. QoS, 3 × 60~s (@sec-res)],
    [3], [Congestionamento, cargas variáveis, falhas (`netem`)], [Parcial], [Gargalo congestionado; cenário agressivo preparado mas não corrido; sem `netem` nem falhas],
    [3], [Otimização de parâmetros e compromissos], [Parcial], [Dimensionamento justificado e compromissos discutidos; sem varrimento de parâmetros],
    [4], [Cenários com diferentes combinações de tráfego (latência em função da carga)], [Não feito], [Só uma combinação de carga, com e sem QoS],
    [4], [Análise quantitativa, gráficos, relatório e vídeo], [Feito], [Este relatório; `analysis/analisar.py`; vídeo],
  ),
  caption: [Cumprimento do enunciado por fase.],
) <tab-enunciado>

= Conclusão e trabalho futuro <sec-concl>

Implementámos uma cadeia de quatro VNFs numa rede emulada no CORE que cobre os cinco aspetos de QoS
propostos: controlo de acesso, classificação, policiamento, escalonamento e monitorização. Cada VNF tem
scripts para a ativar, desativar e consultar, e um teste automático que demonstra o seu efeito
isoladamente. Na experiência antes/depois, com a mesma carga e o mesmo procedimento, a cadeia reduziu
a mediana do RTT da classe EF de 99,35 para 0,42~ms e o p95 de 110,65 para 2,27~ms, reduziu o jitter
do VoIP 11 vezes, eliminou a perda do vídeo e os descartes no gargalo, e manteve os débitos nominais
do VoIP e do vídeo. O custo foi suportado pela classe best-effort: menos 17~% de débito para o _bulk_ e
1,1~% de perda na sonda BE. A firewall bloqueou todas as tentativas do intruso, o policer limitou um
vídeo de 7~Mbit/s a 5,14~Mbit/s, e o monitor mediu bytes por classe coerentes com o tráfego gerado,
visíveis ao vivo num painel Grafana.

Ficam como trabalho futuro: (i) cenários de stress com cargas variáveis, atraso e perda com `tc netem`
e falhas de links, incluindo o cenário agressivo já preparado, e a latência de cada classe em função
da carga; (ii) otimização sistemática dos
parâmetros (taxas, tamanhos de fila, _burst_ do policer) e registo dos compromissos; (iii) um
controlador de escalonamento dinâmico que ajuste as classes do `htb` a partir das métricas já recolhidas pelo Prometheus; (iv) a amostragem por fluxo com
sFlow [13]; (v) a
execução das VNFs em contentores Docker, para isolar recursos e medir o custo dessa camada; e (vi) a
classificação por aprendizagem automática, treinada com os dados recolhidos pelo monitor.

#referencias((
  [S. Blake, D. Black, M. Carlson, E. Davies, Z. Wang e W. Weiss, "An Architecture for Differentiated Services", RFC 2475, IETF, dez. 1998.],
  [K. Nichols, S. Blake, F. Baker e D. Black, "Definition of the Differentiated Services Field (DS Field) in the IPv4 and IPv6 Headers", RFC 2474, IETF, dez. 1998.],
  [B. Davie _et al._, "An Expedited Forwarding PHB (Per-Hop Behavior)", RFC 3246, IETF, mar. 2002.],
  [J. Heinanen, F. Baker, W. Weiss e J. Wroclawski, "Assured Forwarding PHB Group", RFC 2597, IETF, jun. 1999.],
  [ETSI, "Network Functions Virtualisation (NFV); Architectural Framework", ETSI GS NFV 002, 2014.],
  [ITU-T, "One-way transmission time", Recomendação G.114, 2003.],
  [J. Ahrenholz, C. Danilov, T. R. Henderson e J. H. Kim, "CORE: A real-time network emulator", em _Proc. IEEE MILCOM_, 2008.],
  [B. Hubert _et al._, "Linux Advanced Routing & Traffic Control HOWTO", https://lartc.org; manuais `tc`(8), `tc-htb`(8), `tc-tbf`(8), `tc-police`(8).],
  [The Netfilter Project, "netfilter/iptables", https://www.netfilter.org; manuais `iptables`(8), `iptables-extensions`(8).],
  [NetfilterQueue, https://pypi.org/project/NetfilterQueue/; P. Biondi _et al._, "Scapy", https://scapy.net],
  [ESnet, "iperf3", https://software.es.net/iperf/],
  [Prometheus Authors, "Exposition formats", https://prometheus.io/docs/instrumenting/exposition_formats/],
  [P. Phaal, S. Panchen e N. McKee, "InMon Corporation's sFlow: A Method for Monitoring Traffic in Switched and Routed Networks", RFC 3176, IETF, set. 2001.],
))
