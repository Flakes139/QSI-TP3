# Bateria de testes no CORE (passo 8a)

Scripts para correr **na VM**, num terminal normal (fora dos nós), com a sessão do CORE em **Start há ~40 s** (OSPF convergido). Cada teste verifica ou aplica o que precisa (tbf do gargalo, servidores), escreve `[OK]` ou `[FALHA]` em cada verificação e termina com uma linha `RESULTADO TXX: PASSOU`, `FALHOU (motivo)` ou `ERRO DE AMBIENTE (motivo)`. O código de saída é 0, 1 ou 2, respetivamente. Os critérios de aceitação, com as tolerâncias, estão em variáveis no topo de cada script.

## Como correr

```bash
sudo bash /home/core/qsi/testes/correr_todos.sh            # todos, por ordem (~14 min)
sudo bash /home/core/qsi/testes/correr_todos.sh T12        # só a firewall do R1 (passo 11)
sudo bash /home/core/qsi/testes/correr_todos.sh T13        # só o classificador do R2 (passo 12)
sudo bash /home/core/qsi/testes/correr_todos.sh T14        # só o policer do R3, com a cadeia R1+R2+R3 (passo 13)
sudo bash /home/core/qsi/testes/correr_todos.sh T15        # só o monitor do R4, com a cadeia completa (passos 14-15)
sudo bash /home/core/qsi/testes/correr_todos.sh T02 T05    # só alguns
sudo bash /home/core/qsi/testes/correr_todos.sh --listar   # lista
sudo bash /home/core/qsi/testes/T03_servidor.sh            # um teste sozinho
```

Também funciona a partir de `/media/sf_QSI-TP3/testes/...`, porque os caminhos são resolvidos pela localização dos scripts. Para escolher a sessão, usar `sudo QSI_SESSAO=/tmp/pycore.N bash ...`. O `correr_todos.sh` continua mesmo que um teste falhe.

Os resultados ficam em `experiments/testes/<AAAAMMDD_HHMMSS>/`: `TXX.txt` com o output de cada teste, `TXX/` com os dados gerados (JSON do iperf3, CSV das sondas, saídas dos scripts) e `RESUMO.txt` com a tabela PASSOU/FALHOU.

O T11 precisa do matplotlib no python3 da VM: `sudo apt install python3-matplotlib`. Sem ele, o T11 dá ERRO DE AMBIENTE (código 2), não FALHOU. O T13 precisa da NetfilterQueue (`sudo apt install build-essential python3-dev python3-pip libnetfilter-queue-dev libnfnetlink-dev` e depois `sudo pip3 install NetfilterQueue`); sem ela dá ERRO DE AMBIENTE. Com o Scapy instalado (`sudo pip3 install scapy`) o T13 também compara o motor `scapy`. O T14 ativa também o classificador, por isso precisa da mesma NetfilterQueue; sem ela, ou se a firewall ou o classificador não ativarem, dá ERRO DE AMBIENTE. O T15 ativa a cadeia completa (também precisa da NetfilterQueue) e usa a porta 9101 da VM para o proxy das métricas.

## Testes

| ID | O que verifica | Passo | Duração |
|---|---|---|---|
| T01 | Corre `check_connectivity.sh` com o tbf aplicado. Esperado: código 0, ≥ 61 OK, 0 FALHA, 0 AVISO, os 4 routers com vizinhos OSPF Full, o tbf no R4 e o limite do CORE no host | 2, 3, 4 | ~20 s |
| T02 | Gargalo com iperf3 TCP do PC-Bulk. Esperado: `bottleneck.sh` idempotente (um único tbf de 10Mbit), limite do CORE numa veth do host, subida com tbf entre 8,5 e 10,3 Mbit/s com os contadores do tbf a subir, descida (`-R`) entre 8,5 e 10,3 Mbit/s, e subida sem tbf ≥ 20 Mbit/s. O tbf é sempre reposto no fim | 3, 4a | ~50 s |
| T03 | `servidor.sh`. Esperado: 6 `[OK]` e as portas 5201–5203/tcp e 5211–5213/udp à escuta; um 2.º arranque sem duplicados (3 iperf3 e 1 eco); `--estado` com código 0; `--parar` a deixar as portas livres e o `--estado` com código 1; no fim volta a arrancar | 5, 5a | ~15 s |
| T04 | `run.sh --so voip -t 10`. Esperado: 0,09–0,11 Mbit/s, perda ≤ 1 %, jitter ≤ 2 ms, sondas com perda ≤ 1 % e p95 ≤ 5 ms | 5 | ~25 s |
| T05 | `run.sh --so video -t 10`. Esperado: 4,6–5,2 Mbit/s, perda ≤ 1 %, jitter ≤ 3 ms | 5 | ~25 s |
| T06 | `run.sh --so bulk -t 10`. Esperado: 8,5–10,3 Mbit/s recebidos | 5 | ~30 s |
| T07 | As 3 sondas ao mesmo tempo, sem carga (`rtt_probe.py` direto). Esperado: perda ≤ 1 %, p50 ≤ 2 ms, p95 ≤ 5 ms, jitter ≤ 1 ms e uma linha de CSV por pacote (±5 %) | 5a | ~25 s |
| T08 | `run.sh -t 30` com as 3 classes, sem QoS. Esperado: sondas com p50 ≥ 10 ms e p95 ≤ 150 ms (fila do tbf cheia), p50 parecidos entre si (máx/mín ≤ 3), bulk entre 2 e 7 Mbit/s, ~600 linhas por CSV. Mostra também os descartes do tbf | 5, 5a | ~50 s |
| T09 | `run.sh --intruso -t 20` e logo a seguir `run.sh -t 10`. Esperado: os dois com código 0 e todos os ficheiros gravados, nenhum `server is busy`. Intruso: o teste vê se a firewall do R1 está ativa (`INTRUSO_ESPERADO=auto`); inativa, que é o normal na bateria, tem de haver tentativas que passaram; ativa, nenhuma | 5 | ~60 s |
| T10 | `baseline.sh -n 1 -t 10 -p 0`. Esperado: código 0 e todos os ficheiros gravados. Com uma regra de teste na mangle do R2, aborta com código 3 e `[ATIVA] R2-Classifier`; com `--forcar` corre e regista no `meta.txt`. A regra é sempre removida no fim | 6 | ~75 s |
| T11 | `analysis/analisar.py` sobre o T10/baseline e o T08/run desta bateria (ou sobre as pastas mais recentes de `experiments/`), mais o modo `--comparar`. Esperado: CSV com dados, séries com o tamanho esperado e 4 PNG | 8 | ~10 s |
| T12 | VNF firewall do R1 (`vnfs/firewall/`). Esperado: `ativar` duas vezes com as mesmas regras (8 + 8 + 9 nas cadeias `QOS_FW`, `QOS_FW_INTRUSO` e `QOS_FW_SERV`, 1 salto na FORWARD, sem duplicados, política ACCEPT). Os PCs legítimos têm ping sem perda, VoIP 0,09–0,11, vídeo 4,6–5,2 e bulk ≥ 5 Mbit/s (5 s cada), bulk `-R` ≥ 5 Mbit/s e as 3 sondas com perda ≤ 1 %, mas ficam bloqueados em 22/80 tcp (regra `fw-drop` a subir); com 100 pings a 100/s, perda ≥ 30 % (limite de 10/s). O PC-Intruso fica bloqueado em tudo (`intruso.sh --firewall`), com os contadores `fwi-*` a subir e nenhum `fws-*`. `check_connectivity.sh --firewall` sem FALHA. `--anti-spoofing` põe o rp_filter a 1 e o rp_filter é reposto depois. `desativar` duas vezes repõe a tabela filter inicial (`estado` com código 3) e o intruso volta a passar. A firewall é sempre desativada no fim | 11 | ~2,5 min |
| T13 | VNF classificador do R2 (`vnfs/classifier/`), com as marcas vistas à entrada do R3 (`verificar_dscp.py capturar`). A mesma carga (VoIP, vídeo, 3 sondas, ping, bulk) corre sem classificador, com o motor `bytes` e com o motor `scapy` (se instalado). Esperado: sem classificador, tudo BE; com ele, udp/5201 e 5211 só EF, udp/5202 e 5212 só AF41, tcp/5203, udp/5213 e ICMP só BE; perda ≤ 1 % no VoIP, vídeo e sonda EF e bulk ≥ 5 Mbit/s; estatísticas com as 3 classes e 0 erros. Datagramas pré-marcados são corrigidos (5212 com EF+ECN 2 chega AF41 com ECN 2). `desativar` repõe a mangle inicial (`estado` com código 3). Grava `T13/comparacao.csv` (RTT da sonda EF, perdas, tempo no Python por pacote em cada cenário) para os gráficos | 12 | ~1,5 min |
| T14 | VNF policer/escalonador do R3 (`vnfs/policer/`), com a cadeia R1 firewall + R2 classificador + R3 policer. Esperado: `ativar` duas vezes com a mesma estrutura (htb `1:` na raiz da eth1, 4 classes, 3 filtros u32 por dsfield, 1 police, folhas pfifo) e `estado` com código 0. Com `run.sh -t 30` e as 3 classes: sonda EF com RTT p50 ≤ 5 ms e p95 ≤ 20 ms (sem QoS: ~99/110 ms), sonda BE com p50 ≥ 5 × o da EF, VoIP com perda ≤ 1 %, vídeo 4,6–5,2 Mbit/s recebidos com perda ≤ 1 %, bulk ≥ 2 Mbit/s, e contadores das classes EF (≥ 1000 pacotes), AF41 (≥ 5000) e BE (≥ 1000) a subir; mostra também os descartes do police e do tbf do R4. Vídeo a 7 Mbit/s durante 10 s: police com ≥ 100 pacotes descartados e overlimits a subir, vídeo recebido 4,5–5,5 Mbit/s. `desativar` duas vezes deixa a eth1 do R3 em `noqueue` (`estado` com código 3). Desativa sempre no fim o policer, o classificador e a firewall | 13 | ~1,5 min |
| T15 | VNF monitor do R4 (`vnfs/monitor/`) e cadeia completa (`scripts/cadeia.sh`, passo 15). Esperado: `ativar` duas vezes com a mesma mangle no R4 (1 salto para `QOS_MON`, 6 regras de contagem com alvo `RETURN`), 1 processo do exporter e 1 do proxy, `estado` com código 0. `/metrics` pelo vcmd no R4 com HELP e TYPE em todas as métricas, 0 linhas inválidas, `qos_exporter_up 1`, as 3 fontes lidas e os contadores da eth1, do tbf e das classes; o proxy da VM (`127.0.0.1:9101`) devolve as mesmas séries. Com a cadeia R1 → R2 → R3 → R4 (`cadeia.sh estado` com as 4 ativas) e `run.sh -t 20 --monitor`: bytes AF41 na eth1 do R4 ≈ vídeo de 5 Mbit/s × 20 s + sonda (±20 %), EF entre 0,7 e 1,5 × (VoIP 0,1 Mbit/s + sonda), BE ≥ 1 MB, tx da eth1 (`/proc/net/dev`) = soma das classes ±15 %, e `run/monitor/debito.csv` com ≥ 10 intervalos. `monitor.sh recolher -t 5` gera CSV com linhas. `desativar` (cadeia + monitor outra vez) deixa o R4 sem `QOS_MON`, sem processos e sem resposta em `/metrics` (`estado` com código 3). Desativa sempre no fim a cadeia e o monitor | 14, 15 | ~1,5 min |
| T16 | Prometheus + Grafana (`monitoring/`, passo 14b). Esperado: `monitoring.sh ativar` com código 0; sem a cadeia, as 3 sondas ao vivo no Prometheus e o R3 inativo; com a cadeia, os 2 targets UP, R2 e R3 ativos, AF41 no R3 entre 4 e 6 Mbit/s, RTT EF p50 ≤ 5 ms e menor do que sem QoS; Grafana ok com o painel `qsi-qos`; `desativar` deixa `estado` com código 3 e sem contentores. Precisa do Docker na VM. |

O T12, o T13, o T14 e o T15 correm depois dos T01–T11 e desativam as suas VNFs no fim, por isso a bateria completa corre sempre sem VNFs. O T10 assume que nenhuma VNF está ativa e o T09 adapta o critério do intruso ao estado da firewall.

## Como reportar

Basta indicar quais os testes que falharam, com a linha `RESULTADO` de cada um, ou fazer commit da pasta `experiments/testes/<data>/` (contém o `RESUMO.txt` e o output de cada teste).

`lib.sh` (funções comuns) e `util.py` (extração de métricas dos JSON e CSV) são usados pelos testes e não se correm sozinhos.
