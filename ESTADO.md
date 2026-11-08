# ESTADO do projeto — TP3 QoSI (QoS com VNFs em CORE)

Este ficheiro é a **fonte de verdade** do progresso. Lido e atualizado pelo agente `tp3-executor` e pelo grupo.

## Legenda

- **Impl.** — `[x]` implementado (código/config/documento existe no repo) · `[ ]` por fazer
- **Teste** — `[x]` testado e validado (com evidência: output, ficheiro de resultados, screenshot) · `[ ]` por testar · `n/a` não aplicável
- **Quem** — `Agente` (pode ser feito no repositório) · `VM` (tem de ser executado pelo grupo na VM com CORE) · `Grupo` (decisão/revisão humana)
- Um passo só passa a **Teste `[x]`** quando há evidência registada na coluna *Notas* ou em `experiments/`.

## Decisões de arquitetura (fixas, salvo indicação em contrário)

| Item | Decisão |
|---|---|
| Emulador | CORE (nós = namespaces Linux → VNFs virtualizadas) |
| Cadeia VNF | PCs → SW1 → **R1-Firewall** → **R2-Classifier** → **R3-Policer** (policiamento + escalonamento) → **R4-Monitor** → SW2 → Servidor |
| Gargalo | Link `l9` (R4-Monitor eth1 ↔ SW2) limitado a **10 Mbit/s** pelo CORE |
| Shaper | `tc htb` em **R3 eth1** a ~9,5 Mbit/s, para a fila se formar no R3 (onde controlamos prioridades) e não no gargalo do CORE — interfaces diferentes, sem conflito de qdiscs |
| Classes | VoIP 10.0.1.10 → DSCP EF (46) · Vídeo 10.0.1.11 → AF41 (34) · Bulk 10.0.1.12 → BE (0) · Intruso 10.0.1.13 → bloqueado no R1 |
| Portas no Servidor (10.0.2.10) | VoIP 5201/udp · Vídeo 5202/udp · Bulk 5203/tcp |
| Tráfego | iperf3 (VoIP: UDP 100 kbit/s, payload 160 B; Vídeo: UDP 5 Mbit/s; Bulk: TCP sem limite) |

## Passos

### Fase 1 — Ambiente e planeamento (entrega da proposta: **semana 3**)

| # | Passo | Quem | Impl. | Teste | Notas |
|---|---|---|---|---|---|
| 1 | Instalar CORE na VM | VM | [x] | [ ] | Confirmar versão do CORE e registá-la no README |
| 2 | Topologia base `tp3_topologia.imn` / `.xml` | Agente | [x] | [ ] | Commit `ae73724` |
| 3 | Gargalo 10 Mbit/s em `l9` + ordem Firewall → Classifier | Agente | [x] | [ ] | Testar: abrir no CORE, `tc qdisc show dev eth1` no R4 deve mostrar o limite. Algumas versões do CORE aplicam-no na veth do lado do host (`sudo tc qdisc show \| grep 10Mbit` na VM); o script do passo 4 verifica os dois sítios |
| 4 | Script de verificação de conectividade (ping de todos os PCs ao Servidor, rotas OSPF, qdiscs) | Agente | [x] | [ ] | `scripts/check_connectivity.sh`. Testar na VM, com a sessão em Start e ~40 s após o arranque (OSPF): `mkdir -p experiments/connectivity && sudo bash scripts/check_connectivity.sh \| tee experiments/connectivity/check_$(date +%Y%m%d_%H%M%S).txt`. Esperado: `Resumo: N OK, 0 FALHA` e código de saída 0 (o PC-Intruso ainda chega ao Servidor; depois do passo 11 usar `--firewall`). Sem `vcmd`: correr com `--local` no terminal de cada nó. Fazer commit do ficheiro gerado como evidência |
| 5 | Scripts de geração de tráfego (VoIP, Vídeo, Bulk, Intruso) e servidores iperf3 | Agente | [ ] | [ ] | `traffic/` |
| 6 | Script de experiência baseline (sem QoS), recolha em JSON | Agente | [ ] | [ ] | `experiments/baseline/` |
| 7 | Executar baseline na VM e guardar resultados no repo | VM | [ ] | [ ] | Depende de 4–6 |
| 8 | Script de análise: JSON iperf3 → CSV + gráficos (jitter, perda, throughput por classe) | Agente | [ ] | [ ] | `analysis/` |
| 9 | Rascunho da proposta (2–3 pág.): diagrama, aspetos QoS, ferramentas, Gantt, resultados baseline | Agente | [ ] | n/a | `docs/proposta.md`; Grupo revê e exporta para PDF |
| 10 | Rever e submeter proposta (PDF) | Grupo | [ ] | n/a | Prazo: semana 3 |

### Fase 2 — Implementação das VNFs (semanas 3–4)

| # | Passo | Quem | Impl. | Teste | Notas |
|---|---|---|---|---|---|
| 11 | VNF Controlo de Acesso (R1): iptables/nftables — permitir PCs legítimos, bloquear Intruso, registar drops | Agente | [ ] | [ ] | `vnfs/firewall/` |
| 12 | VNF Classificação (R2): marcação DSCP (iptables mangle e/ou Scapy) por IP/porta/protocolo | Agente | [ ] | [ ] | `vnfs/classifier/` |
| 13 | VNF Policiamento + Escalonamento (R3): `tc htb` com classes por DSCP, prioridade EF, policer (token bucket) para o vídeo | Agente | [ ] | [ ] | `vnfs/policer/` |
| 14 | VNF Monitorização (R4): recolha de métricas (contadores de interface, `tc -s`), exportação Prometheus, dashboard Grafana | Agente | [ ] | [ ] | `vnfs/monitor/` |
| 15 | Orquestração da cadeia: script que ativa/desativa cada VNF nos nós do CORE | Agente | [ ] | [ ] | `scripts/chain_up.sh`, `scripts/chain_down.sh` |
| 16 | Testar cada VNF isoladamente na VM e guardar evidência | VM | [ ] | [ ] | Depende de 11–15 |

### Fase 3 — Integração, teste e otimização (semanas 5–6)

| # | Passo | Quem | Impl. | Teste | Notas |
|---|---|---|---|---|---|
| 17 | Cenários de stress: congestionamento, carga variável, atraso/perda com `tc netem`, falhas | Agente | [ ] | [ ] | `experiments/scenarios/` |
| 18 | Experiência antes/depois (sem QoS vs cadeia completa) | VM | [ ] | [ ] | |
| 19 | Otimização de parâmetros (taxas, pesos, burst) + registo de compromissos | Agente | [ ] | [ ] | |
| 20 | Relatório de progresso (3–5 pág.) com excertos de código, resultados, screenshots | Agente | [ ] | n/a | `docs/progresso.md`; prazo semana 5 |

### Fase 4 — Análise e relatório final (semana 7)

| # | Passo | Quem | Impl. | Teste | Notas |
|---|---|---|---|---|---|
| 21 | Experiências finais (ex.: latência em função da carga) | VM | [ ] | [ ] | |
| 22 | Relatório final (10–15 pág., referências IEEE/APA) | Agente | [ ] | n/a | `docs/relatorio.md` |
| 23 | Vídeo de demonstração (5–10 min) | Grupo | [ ] | n/a | Link no relatório |

## Histórico

| Data | Passo(s) | O que foi feito | Por |
|---|---|---|---|
| 2026-11-06 | 2 | Topologia criada no CORE (`.imn` e `.xml`) | Grupo |
| 2026-11-06 | 3 | Gargalo de 10 Mbit/s no link R4–SW2; R1 passa a Firewall e R2 a Classifier | Claude |
| 2026-11-06 | — | Criados `ESTADO.md`, README atualizado e agente `tp3-executor` | Claude |
| 2026-11-07 | 4 | `scripts/check_connectivity.sh`: verifica IPs, ip_forward, rotas OSPF, próximo salto ao longo da cadeia, vizinhos OSPF, pings PCs → Servidor e limite de 10 Mbit/s no l9 (modo VM via `vcmd` ou modo nó `--local`). Só verificado com `bash -n`, falta teste na VM | tp3-executor |
