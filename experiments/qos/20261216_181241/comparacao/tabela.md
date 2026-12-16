# Comparação antes/depois: sem QoS vs cadeia completa (passo 18)

- **Baseline (sem QoS):** `/home/core/qsi/experiments/baseline/20261206_001357` (3 repetição(ões), 60 s por repetição)
- **Com QoS (cadeia R1→R4):** `/home/core/qsi/experiments/qos/20261216_181241` (3 repetição(ões), 60 s por repetição, cenário normal (vídeo 5M, 1 fluxo bulk))
- Valores: média ± desvio-padrão amostral entre repetições. Variação: diferença relativa da QoS em relação à baseline, ou fator (÷/×) quando muda mais de 10 vezes.
- Limites da proposta: VoIP latência ≤ 150 ms (comparada com o RTT p95 da sonda EF, que é ida e volta, por isso conservador), jitter ≤ 30 ms, perda ≤ 1 %; vídeo débito ≈ 5 Mbit/s (≥ 4,75) e perda ≤ 1 %.
- As sondas de RTT (UDP, 20 pkt/s, 64 B) usam as portas classificadas como EF/AF41/BE; sem QoS são todas BE.

## Métricas por classe

| Classe | Métrica | Unid. | Baseline | QoS | Variação | Limite | Cumpre (base) | Cumpre (QoS) |
|---|---|---|---|---|---|---|---|---|
| VoIP (EF) | Débito recebido | Mbit/s | 0,100 ± 0,000 | 0,100 ± 0,000 | ≈ 0 % |  |  |  |
| VoIP (EF) | Jitter (iperf3) | ms | 2,397 ± 0,493 | 0,218 ± 0,238 | ÷ 11 | ≤ 30 ms | sim | sim |
| VoIP (EF) | Perda | % | 0,02 ± 0,02 | 0,00 ± 0,00 | -100 % | ≤ 1 % | sim | sim |
| Sonda EF | RTT p50 | ms | 99,35 ± 1,38 | 0,42 ± 0,06 | ÷ 234 |  |  |  |
| Sonda EF | RTT p95 | ms | 110,65 ± 0,14 | 2,27 ± 0,61 | ÷ 49 | ≤ 150 ms | sim | sim |
| Sonda EF | RTT p99 | ms | 111,72 ± 0,18 | 10,92 ± 0,11 | ÷ 10 |  |  |  |
| Sonda EF | Jitter do RTT | ms | 1,845 ± 0,031 | 0,843 ± 0,047 | -54 % |  |  |  |
| Sonda EF | Perda | % | 0,00 ± 0,00 | 0,00 ± 0,00 | — |  |  |  |
| Vídeo (AF41) | Débito recebido | Mbit/s | 5,000 ± 0,000 | 5,000 ± 0,000 | ≈ 0 % | ≥ 4,75 Mbit/s | sim | sim |
| Vídeo (AF41) | Jitter (iperf3) | ms | 2,453 ± 0,526 | 1,876 ± 2,102 | -24 % |  |  |  |
| Vídeo (AF41) | Perda | % | 0,37 ± 0,04 | 0,00 ± 0,00 | ÷ 348 | ≤ 1 % | sim | sim |
| Sonda AF41 | RTT p50 | ms | 99,27 ± 1,40 | 0,61 ± 0,21 | ÷ 163 |  |  |  |
| Sonda AF41 | RTT p95 | ms | 110,62 ± 0,11 | 31,49 ± 4,56 | -72 % |  |  |  |
| Sonda AF41 | RTT p99 | ms | 111,64 ± 0,20 | 46,03 ± 9,55 | -59 % |  |  |  |
| Sonda AF41 | Perda | % | 0,00 ± 0,00 | 0,06 ± 0,05 | de 0 |  |  |  |
| Bulk (BE) | Débito recebido | Mbit/s | 4,998 ± 0,001 | 4,132 ± 0,041 | -17 % |  |  |  |
| Bulk (BE) | Retransmissões TCP |  | 71 ± 3 | 58 ± 3 | -17 % |  |  |  |
| Sonda BE | RTT p50 | ms | 99,36 ± 1,33 | 78,13 ± 0,80 | -21 % |  |  |  |
| Sonda BE | RTT p95 | ms | 110,64 ± 0,14 | 104,81 ± 1,88 | -5 % |  |  |  |
| Sonda BE | RTT p99 | ms | 111,64 ± 0,14 | 115,06 ± 4,44 | +3 % |  |  |  |
| Sonda BE | Perda | % | 0,00 ± 0,00 | 1,14 ± 0,24 | de 0 |  |  |  |

## Contadores das VNFs e do gargalo (por repetição)

| Onde | Contador | Unid. | Baseline | QoS |
|---|---|---|---|---|
| R4 tbf (gargalo) | Pacotes descartados por repetição |  | 188 ± 8 | 0 ± 0 |
| R3 police AF41 | Pacotes descartados por repetição |  | — | 0 ± 0 |
| R3 htb 1:10 EF | Pacotes descartados (fila) |  | — | 0 ± 0 |
| R3 htb 1:20 AF41 | Pacotes descartados (fila) |  | — | 1 ± 1 |
| R3 htb 1:30 BE | Pacotes descartados (fila) |  | — | 74 ± 6 |
| R3 htb 1:10 EF | Pacotes enviados |  | — | 5929 ± 4 |
| R3 htb 1:20 AF41 | Pacotes enviados |  | — | 32450 ± 1 |
| R3 htb 1:30 BE | Pacotes enviados |  | — | 25252 ± 286 |
| Monitor R4 EF | Bytes IP na eth1 por repetição | MB | — | 0,99 ± 0,00 |
| Monitor R4 AF41 | Bytes IP na eth1 por repetição | MB | — | 38,48 ± 0,00 |
| Monitor R4 BE | Bytes IP na eth1 por repetição | MB | — | 35,98 ± 0,39 |
| Monitor R4 EF | Débito médio na eth1 | Mbit/s | — | 0,118 ± 0,000 |
| Monitor R4 AF41 | Débito médio na eth1 | Mbit/s | — | 4,597 ± 0,002 |
| Monitor R4 BE | Débito médio na eth1 | Mbit/s | — | 4,298 ± 0,046 |

Baseline: sem VNFs, por isso sem contadores do R3; o monitor do R4 só aparece se estava ativo. Os bytes do monitor são bytes IP (sem Ethernet) contados antes do tbf, durante toda a repetição (o bulk começa 5 s antes e acaba 2 s depois das outras classes).
