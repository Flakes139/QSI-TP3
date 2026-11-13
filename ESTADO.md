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
| 1 | Instalar CORE na VM | VM | [x] | [x] | CORE 7.5.2 (202111010), registado no README. Evidência: `experiments/connectivity/check_20261108_155239.txt` (sessão `/tmp/pycore.40453` a correr, `vcmd` funcional) |
| 2 | Topologia base `tp3_topologia.imn` / `.xml` | Agente | [x] | [x] | Commit `ae73724`. Evidência: `experiments/connectivity/check_20261108_155239.txt` (todos os nós e IPs conforme a topologia) |
| 3 | Gargalo 10 Mbit/s em `l9` + ordem Firewall → Classifier | Agente | [x] | [x] | Teste `[x]` **só para a presença do limite**. Evidência: `experiments/connectivity/check_20261108_155239.txt` — `limite de 10 Mbit/s aplicado pelo CORE no lado do host: dev veth8.1.9b`; dentro do R4 a `eth1` tem `qdisc noqueue`. No CORE 7.5.2 o limite fica na veth do lado do host (`veth8.1.9b`, par da `eth1` do R4). A qdisc de saída dessa veth atua sobre o tráfego que **entra** no R4 vindo do SW2, ou seja, o sentido Servidor → clientes. **Ainda não está provado** que o sentido clientes → Servidor também esteja limitado: ver passo 4a |
| 4 | Script de verificação de conectividade (ping de todos os PCs ao Servidor, rotas OSPF, qdiscs) | Agente | [x] | [x] | `scripts/check_connectivity.sh`. Evidência: `experiments/connectivity/check_20261108_155239.txt` — `Resumo: 60 OK, 0 FALHA, 0 AVISO`. Para repetir, com a sessão em Start e ~40 s após o arranque (OSPF): `sudo bash scripts/check_connectivity.sh` (grava sozinho em `experiments/connectivity/check_<AAAAMMDD_HHMMSS>.txt`; `--no-save` para não gravar). Esperado: `Resumo: N OK, 0 FALHA` e código de saída 0 (o PC-Intruso ainda chega ao Servidor; depois do passo 11 usar `--firewall`). A gravação automática foi acrescentada depois do teste e ainda não correu na VM |
| 4a | Validar o gargalo com iperf3 nos dois sentidos | VM | [ ] | [ ] | **Bloqueia a baseline (passos 6 e 7).** Com a sessão em Start, no terminal do nó Servidor: `iperf3 -s`. No terminal do PC-Bulk: `iperf3 -c 10.0.2.10 -t 10` (clientes → Servidor) e depois `iperf3 -c 10.0.2.10 -t 10 -R` (Servidor → clientes). Esperado: cerca de 9,5 a 10 Mbit/s na linha `receiver` dos dois testes. Guardar os outputs em `experiments/connectivity/` (ex.: `iperf3 -c 10.0.2.10 -t 10 \| tee <repo>/experiments/connectivity/iperf_up.txt` e, com `-R`, `iperf_down.txt`; `<repo>` é o caminho absoluto do repositório, porque o terminal do nó não abre na raiz). Se um dos sentidos passar bem acima de 10 Mbit/s (ex.: centenas de Mbit/s): 1) na VM, fora dos nós, correr `sudo tc qdisc show \| grep veth` e confirmar em que veth do host está o limite de 10 Mbit/s (o link l9 tem duas pontas, R4 eth1 e SW2; é preciso limite nos dois sentidos); 2) se só uma ponta tiver limite, mudar o gargalo para dentro do R4 (`tc` na `eth1` do R4, aplicado por um script em `scripts/`), retirar ou manter a `bandwidth` do l9 de forma coerente nos `.imn` e `.xml`, e registar a alteração nas Decisões de arquitetura |
| 5 | Scripts de geração de tráfego (VoIP, Vídeo, Bulk, Intruso) e servidores iperf3 | Agente | [ ] | [ ] | `traffic/` |
| 6 | Script de experiência baseline (sem QoS), recolha em JSON | Agente | [ ] | [ ] | `experiments/baseline/`. Os resultados só são válidos depois do passo 4a |
| 7 | Executar baseline na VM e guardar resultados no repo | VM | [ ] | [ ] | Depende de 4, 4a, 5 e 6 |
| 8 | Script de análise: JSON iperf3 → CSV + gráficos (jitter, perda, throughput por classe) | Agente | [ ] | [ ] | `analysis/` |
| 9 | Proposta (2–3 pág.): diagrama, aspetos QoS, ferramentas, Gantt | Agente | [x] | n/a | `docs/proposta.typ` (Typst). Compilar: `typst compile docs/proposta.typ`. Sem resultados de baseline (passos 4a–7 por fazer): a proposta descreve o estado atual e o risco do gargalo. Topologia e Gantt são imagens a colocar em `docs/img/topologia.png` e `docs/img/gantt.png`. Compila (Typst 0.15.1) em 3 páginas com imagens provisórias. Falta preencher os nomes do grupo |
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
| 2026-11-08 | 1, 2, 3, 4 | Teste na VM (CORE 7.5.2): `sudo bash scripts/check_connectivity.sh` sem erros, `Resumo: 60 OK, 0 FALHA, 0 AVISO`; limite de 10 Mbit/s encontrado na veth do host `veth8.1.9b` (R4 `eth1` com `qdisc noqueue`). Evidência em `experiments/connectivity/check_20261108_155239.txt` | Grupo |
| 2026-11-08 | 1–4, 4a | `check_connectivity.sh` passa a gravar o output em `experiments/connectivity/check_<AAAAMMDD_HHMMSS>.txt` (pasta resolvida a partir do script, código de saída preservado, `chown` para `$SUDO_USER`, opção `--no-save`); verificado com `bash -n` e com um teste local em Windows dos códigos de saída 1 e 2 e da igualdade ecrã/ficheiro, ainda sem teste na VM. Passos 1, 2 e 4 marcados testados, passo 3 só para a presença do limite. Criado o passo 4a (iperf3 nos dois sentidos), que bloqueia a baseline. Versão do CORE registada no README | tp3-executor |
| 2026-11-13 | 9 | Proposta da Fase 1 escrita em Typst (`docs/proposta.typ`): objetivo, topologia, cadeia de VNFs, classes de tráfego, metodologia, estado atual, Gantt S1–S7 e referências | Claude |
| 2026-11-13 | 9 | Diagrama da topologia e Gantt da proposta passam a imagens (`docs/img/`); tabelas alinhadas à esquerda. Compilação verificada com Typst 0.15.1 | Claude |
