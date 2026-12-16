# Comparação antes/depois: sem QoS vs cadeia completa (passo 18)

- **Baseline (sem QoS):** `/home/core/qsi/experiments/baseline/20261206_001357` (3 repetição(ões), 60 s por repetição)
- **Com QoS (cadeia R1→R4):** `/home/core/qsi/experiments/qos/20261216_181152_rapido` (1 repetição(ões), 20 s por repetição, cenário normal (vídeo 5M, 1 fluxo bulk))
- Valores: média ± desvio-padrão amostral entre repetições. Variação: diferença relativa da QoS em relação à baseline, ou fator (÷/×) quando muda mais de 10 vezes.
- Limites da proposta: VoIP latência ≤ 150 ms (comparada com o RTT p95 da sonda EF, que é ida e volta, por isso conservador), jitter ≤ 30 ms, perda ≤ 1 %; vídeo débito ≈ 5 Mbit/s (≥ 4,75) e perda ≤ 1 %.
- As sondas de RTT (UDP, 20 pkt/s, 64 B) usam as portas classificadas como EF/AF41/BE; sem QoS são todas BE.

## Métricas por classe

| Classe | Métrica | Unid. | Baseline | QoS | Variação | Limite | Cumpre (base) | Cumpre (QoS) |
|---|---|---|---|---|---|---|---|---|
| VoIP (EF) | Débito recebido | Mbit/s | 0,100 ± 0,000 | 0,100 | ≈ 0 % |  |  |  |
| VoIP (EF) | Jitter (iperf3) | ms | 2,397 ± 0,493 | 0,051 | ÷ 47 | ≤ 30 ms | sim | sim |
| VoIP (EF) | Perda | % | 0,02 ± 0,02 | 0,00 | -100 % | ≤ 1 % | sim | sim |
| Sonda EF | RTT p50 | ms | 99,35 ± 1,38 | 0,35 | ÷ 281 |  |  |  |
| Sonda EF | RTT p95 | ms | 110,65 ± 0,14 | 0,89 | ÷ 124 | ≤ 150 ms | sim | sim |
| Sonda EF | RTT p99 | ms | 111,72 ± 0,18 | 2,15 | ÷ 52 |  |  |  |
| Sonda EF | Jitter do RTT | ms | 1,845 ± 0,031 | 0,245 | -87 % |  |  |  |
| Sonda EF | Perda | % | 0,00 ± 0,00 | 0,00 | — |  |  |  |
| Vídeo (AF41) | Débito recebido | Mbit/s | 5,000 ± 0,000 | 5,000 | ≈ 0 % | ≥ 4,75 Mbit/s | sim | sim |
| Vídeo (AF41) | Jitter (iperf3) | ms | 2,453 ± 0,526 | 2,939 | +20 % |  |  |  |
| Vídeo (AF41) | Perda | % | 0,37 ± 0,04 | 0,00 | -100 % | ≤ 1 % | sim | sim |
| Sonda AF41 | RTT p50 | ms | 99,27 ± 1,40 | 0,37 | ÷ 266 |  |  |  |
| Sonda AF41 | RTT p95 | ms | 110,62 ± 0,11 | 24,56 | -78 % |  |  |  |
| Sonda AF41 | RTT p99 | ms | 111,64 ± 0,20 | 31,23 | -72 % |  |  |  |
| Sonda AF41 | Perda | % | 0,00 ± 0,00 | 0,00 | — |  |  |  |
| Bulk (BE) | Débito recebido | Mbit/s | 4,998 ± 0,001 | 4,874 | -2 % |  |  |  |
| Bulk (BE) | Retransmissões TCP |  | 71 ± 3 | 30 | -58 % |  |  |  |
| Sonda BE | RTT p50 | ms | 99,36 ± 1,33 | 77,78 | -22 % |  |  |  |
| Sonda BE | RTT p95 | ms | 110,64 ± 0,14 | 103,52 | -6 % |  |  |  |
| Sonda BE | RTT p99 | ms | 111,64 ± 0,14 | 112,09 | ≈ 0 % |  |  |  |
| Sonda BE | Perda | % | 0,00 ± 0,00 | 1,75 | de 0 |  |  |  |

## Contadores das VNFs e do gargalo (por repetição)

| Onde | Contador | Unid. | Baseline | QoS |
|---|---|---|---|---|
| R4 tbf (gargalo) | Pacotes descartados por repetição |  | 188 ± 8 | 0 |
| R3 police AF41 | Pacotes descartados por repetição |  | — | 0 |
| R3 htb 1:10 EF | Pacotes descartados (fila) |  | — | 0 |
| R3 htb 1:20 AF41 | Pacotes descartados (fila) |  | — | 0 |
| R3 htb 1:30 BE | Pacotes descartados (fila) |  | — | 40 |
| R3 htb 1:10 EF | Pacotes enviados |  | — | 1979 |
| R3 htb 1:20 AF41 | Pacotes enviados |  | — | 10818 |
| R3 htb 1:30 BE | Pacotes enviados |  | — | 11874 |
| Monitor R4 EF | Bytes IP na eth1 por repetição | MB | — | 0,33 |
| Monitor R4 AF41 | Bytes IP na eth1 por repetição | MB | — | 12,83 |
| Monitor R4 BE | Bytes IP na eth1 por repetição | MB | — | 17,11 |
| Monitor R4 EF | Débito médio na eth1 | Mbit/s | — | 0,098 |
| Monitor R4 AF41 | Débito médio na eth1 | Mbit/s | — | 3,801 |
| Monitor R4 BE | Débito médio na eth1 | Mbit/s | — | 5,068 |

Baseline: sem VNFs, por isso sem contadores do R3; o monitor do R4 só aparece se estava ativo. Os bytes do monitor são bytes IP (sem Ethernet) contados antes do tbf, durante toda a repetição (o bulk começa 5 s antes e acaba 2 s depois das outras classes).
