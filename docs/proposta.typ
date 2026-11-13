// Proposta — TP3 QoSI (Fase 1)
// Compilar: typst compile docs/proposta.typ   (gera docs/proposta.pdf)

#set document(title: "TP3 — Proposta: QoS com VNFs", author: "Grupo QSI-TP3")
#set page(
  paper: "a4",
  margin: (x: 2cm, top: 1.8cm, bottom: 1.8cm),
  numbering: "1 / 1",
)
#set text(lang: "pt", region: "pt", size: 10pt)
#set par(justify: true, leading: 0.6em)
#set heading(numbering: "1.")
#show heading.where(level: 1): it => block(above: 1.1em, below: 0.6em, text(size: 11.5pt, it))
#show heading.where(level: 2): it => block(above: 0.9em, below: 0.5em, text(size: 10.5pt, it))
#show figure.caption: set text(size: 8.5pt)
#show table: set text(size: 8.5pt)
#show table: set par(justify: false)
#set table(align: left + horizon)

// ---------------------------------------------------------------- título
#align(center)[
  #text(size: 9pt)[Universidade do Minho · Qualidade de Serviço na Internet · 2026/2027]
  #v(0.2em)
  #text(size: 15pt, weight: "bold")[TP3 — Implementação de mecanismos de QoS usando VNFs]
  #v(0.1em)
  #text(size: 11pt)[Proposta e planeamento (Fase 1)]
  #v(0.3em)
  #text(size: 9pt)[
    Gonçalo Freitas (pg65413) · Vasco Gonçalves (pg64040) · Bruno Marinho (pg65767)
  ]
]

= Objetivo e âmbito

Propomos implementar uma cadeia de funções de rede virtualizadas (VNFs) que aplica QoS a três tipos de
tráfego que competem por um gargalo: VoIP (sensível à latência e ao jitter), streaming de vídeo (débito
elevado) e transferência de dados em massa (best-effort). Um quarto cliente gera tráfego não
autorizado. Os aspetos de QoS selecionados e as ferramentas de cada VNF estão descritos na @sec-qos.
O impacto de cada VNF vai ser medido pela comparação das métricas (débito, latência, jitter e perda)
com e sem a cadeia ativa.

= Ambiente e topologia

A rede é emulada no *CORE 7.5.2* [5], numa máquina virtual Linux. Cada nó do CORE é um namespace Linux
isolado, com pilha de rede própria. Cada VNF é assim uma função de rede em software, sem hardware
dedicado, como no modelo NFV [3], e pode ser ativada ou desativada por script, o que torna as
experiências reprodutíveis. A topologia (@fig-topo) liga quatro clientes a um servidor através de
quatro routers em cadeia, um por VNF. O encaminhamento é feito por OSPFv2. O link R4–SW2 está limitado
a *10 Mbit/s* para criar congestionamento: sem um gargalo, a QoS não tem efeito mensurável.

#figure(
  image("img/topologia.png", width: 100%),
  caption: [Topologia no CORE e cadeia de serviço. Os clientes estão em 10.0.1.0/24, com R1 (10.0.1.1) como
    gateway. Os routers ligam-se por 10.0.12.0/24, 10.0.23.0/24 e 10.0.34.0/24, e o servidor está em
    10.0.2.0/24. O link R4–SW2 está limitado a 10 Mbit/s.],
) <fig-topo>

= Aspetos de QoS selecionados e ferramentas VNF <sec-qos>

== Aspetos de QoS selecionados

O enunciado exige, no mínimo, classificação, policiamento e monitorização. Selecionámos *os cinco
aspetos*, seguindo o modelo DiffServ [1, 2]: o tráfego é filtrado à entrada, marcado com um DSCP e
tratado por classe no ponto de congestionamento.

+ *Controlo de acesso* (VNF Firewall, R1): só o tráfego autorizado entra na rede.
+ *Classificação* (VNF Classifier, R2): cada fluxo é identificado e marcado com a sua classe DSCP.
+ *Policiamento* (VNF Policer, R3): o vídeo é limitado por um token bucket, para não monopolizar o link.
+ *Escalonamento* (VNF Policer, R3): filas por classe, com prioridade estrita para o VoIP.
+ *Monitorização* (VNF Monitor, R4): métricas por classe recolhidas e visualizadas em tempo real.

A ordem da cadeia é Firewall → Classifier → Policer → Monitor (@fig-topo). A firewall vem *antes* do
classificador, para que o tráfego não autorizado seja descartado sem consumir recursos das VNFs
seguintes. O R3 molda o tráfego a ≈9,5 Mbit/s, ligeiramente abaixo do gargalo de 10 Mbit/s. Assim, a
fila forma-se no R3, onde as prioridades são controladas, e não na fila genérica do link.

== Ferramentas VNF

Cada VNF é implementada com ferramentas de código aberto do kernel Linux ou do seu ecossistema
(@tab-vnf).

#figure(
  table(
    columns: (auto, 1.25fr, 1fr, 1.25fr),
    stroke: 0.4pt + luma(170),
    inset: 4pt,
    table.header([*Aspeto (VNF, nó)*], [*O que faz*], [*Ferramenta VNF*], [*Porquê esta ferramenta*]),
    [Controlo de acesso \ (Firewall, R1)],
    [Aceita os clientes legítimos nas portas 5201–5203. Descarta o PC-Intruso e o restante tráfego, e regista os descartes.],
    [`iptables` (tabela filter)],
    [Firewall stateful do kernel, com contadores por regra que medem os descartes.],

    [Classificação \ (Classifier, R2)],
    [Marca o DSCP por IP de origem, porta e protocolo: VoIP → EF (46), vídeo → AF41 (34), bulk → BE (0).],
    [`iptables` (tabela mangle, alvo `DSCP`); Scapy],
    [A marcação é feita no kernel, sem custo de user space. O Scapy serve para inspecionar e validar as marcas.],

    [Policiamento \ (Policer, R3)],
    [Token bucket que limita o vídeo (AF41) a 5 Mbit/s e descarta o excesso.],
    [`tc` (`police`, TBF)],
    [Implementação de token bucket no kernel, com taxa e burst configuráveis.],

    [Escalonamento \ (Policer, R3)],
    [Shaper a 9,5 Mbit/s com três classes: EF com prioridade estrita, AF41 e BE com partilha da capacidade restante.],
    [`tc` (HTB e filtros por DSCP)],
    [O HTB combina prioridades com taxas mínimas e máximas por classe.],

    [Monitorização \ (Monitor, R4)],
    [Recolhe débito, ocupação das filas e descartes por classe e por interface, e mostra-os num dashboard.],
    [`tc -s`, exporter Python, Prometheus, Grafana],
    [Séries temporais com consulta e visualização em tempo real, como pede o enunciado.],
  ),
  caption: [Aspetos de QoS selecionados, VNF que os implementa e ferramentas usadas.],
) <tab-vnf>

*Orquestração:* scripts bash que, através do `vcmd` do CORE, ativam e desativam cada VNF no seu nó.
São uma alternativa leve a uma framework MANO e permitem medir cada VNF isoladamente e a cadeia
completa.

= Cenários de tráfego e metodologia de avaliação

#figure(
  table(
    columns: (auto, auto, auto, auto, 1.2fr, 1.4fr),
    stroke: 0.4pt + luma(170),
    inset: 4pt,
    table.header([*Classe*], [*Origem*], [*DSCP*], [*Destino*], [*Perfil (gerador)*], [*Requisito*]),
    [VoIP], [10.0.1.10], [EF (46)], [5201/udp], [iperf3 UDP, 100 kbit/s, 160 B], [Latência ≤ 150 ms [4], jitter ≤ 30 ms, perda ≤ 1 %],
    [Vídeo], [10.0.1.11], [AF41 (34)], [5202/udp], [iperf3 UDP, 5 Mbit/s], [Débito ≈ 5 Mbit/s, perda ≤ 1 %],
    [Bulk], [10.0.1.12], [BE (0)], [5203/tcp], [iperf3 TCP, sem limite], [Best-effort: usa a capacidade restante],
    [Intruso], [10.0.1.13], [—], [portas não autorizadas], [ligações a serviços não permitidos], [Bloqueado no R1],
  ),
  caption: [Classes de tráfego. O bulk, sozinho, satura o gargalo de 10 Mbit/s.],
) <tab-trafego>

Cada experiência corre as classes em simultâneo durante 60 s e repete-se pelo menos 3 vezes. Os
resultados do iperf3 são guardados em JSON e convertidos em CSV e gráficos. As métricas são débito,
jitter e perda (iperf3), RTT (`ping`) e descartes e ocupação de fila por classe (`tc -s`). As
configurações a comparar são:

- *A — baseline:* gargalo ativo, sem VNFs;
- *B — cada VNF isolada:* valida a função de cada VNF;
- *C — cadeia completa:* todas as VNFs ativas.

Na Fase 3 juntam-se cenários de stress: carga variável do bulk, atraso e perda introduzidos com
`tc netem`, e falha de um link. A análise final inclui os compromissos observados, como a perda de
débito do bulk em troca de menor jitter no VoIP.

= Estado atual

O ambiente está operacional e a topologia está definida em `.imn` e `.xml`. Um script de verificação
automática confirmou na VM o endereçamento, a convergência do OSPF, a conectividade de todos os
clientes ao servidor e a presença do limite de 10 Mbit/s: 60 verificações corretas e nenhuma falha,
com o resultado guardado no repositório. Falta medir o gargalo com iperf3 nos dois sentidos. No CORE
7.5.2, o limite é aplicado na interface virtual do lado do host, o que pode limitar só um dos
sentidos. Se isso se confirmar, a mitigação é aplicar o limite com `tc` dentro do R4. O progresso é
registado no repositório Git (`ESTADO.md`).

= Planeamento

#figure(
  image("img/gantt.png", width: 100%),
  caption: [Planeamento do projeto por semanas (S1–S7). As fases seguem o enunciado; a semana atual (S3) corresponde à entrega desta proposta.],
) <fig-gantt>

#v(0.4em)
#text(size: 8.5pt)[
  *Referências* \
  [1] S. Blake _et al._, "An Architecture for Differentiated Services", RFC 2475, IETF, 1998. \
  [2] K. Nichols _et al._, "Definition of the Differentiated Services Field (DS Field)", RFC 2474, IETF, 1998. \
  [3] ETSI, "Network Functions Virtualisation (NFV); Architectural Framework", ETSI GS NFV 002, 2014. \
  [4] ITU-T, "One-way transmission time", Recomendação G.114, 2003. \
  [5] J. Ahrenholz, C. Danilov, T. R. Henderson e J. H. Kim, "CORE: A real-time network emulator", IEEE MILCOM, 2008.
]
