# Guião do vídeo de demonstração (TP3)

Duração alvo: **cerca de 8 minutos** (o enunciado pede 5 a 10). Gravar o ecrã inteiro da VM com o OBS Studio.
Publicar no YouTube como **"Não listado"** e pôr o link nos dois marcadores `LINK DO VÍDEO` de `relatorio/relatorio.typ`.

## Antes de gravar

1. Abrir `tp3_topologia.imn` no CORE, carregar em **Start** e esperar cerca de 40 s (convergência do OSPF).
2. Aumentar a letra do terminal (Ctrl + `+`) para os comandos se lerem no vídeo.
3. Preparar a rede:

   ```bash
   cd /home/core/qsi
   sudo bash scripts/bottleneck.sh
   sudo bash scripts/check_connectivity.sh --no-save
   ```

   O check tem de dar **0 FALHA**.
4. Ligar o painel do Grafana (passo 14b):

   ```bash
   sudo bash monitoring/monitoring.sh ativar
   ```

   Abrir no Firefox da VM `http://localhost:3000/d/qsi-qos?from=now-5m&to=now&kiosk` (painel em ecrã inteiro, últimos 5 minutos). Pôr o Firefox e o terminal **lado a lado**, para se verem os comandos e os gráficos ao mesmo tempo.
5. Deixar abertos `experiments/qos/20261216_181241/comparacao/rtt_percentis.png` e `comparacao/tabela.md`.
6. Fazer um ensaio completo sem gravar. No fim do ensaio, esperar 5 minutos (ou reiniciar o painel com `monitoring.sh desativar --apagar-dados` e `ativar`) para os gráficos começarem vazios na gravação.

## Guião

### 1. Introdução (≈ 1 min)

Mostrar a topologia no CORE e explicar:

- o objetivo: dar QoS ao VoIP e ao vídeo num gargalo de 10 Mbit/s, usando VNFs;
- a cadeia: **R1 Firewall → R2 Classificador → R3 Policer/HTB → R4 Monitor**;
- os PCs VoIP, Vídeo, Bulk e Intruso, e o Servidor.

### 2. O problema sem QoS (≈ 1,5 min)

```bash
sudo bash scripts/cadeia.sh estado
sudo bash traffic/run.sh -t 30 --etiqueta demo_sem_qos
```

- O `estado` mostra as VNFs inativas.
- No resumo final: as **3 sondas, incluindo o VoIP, com RTT de cerca de 100 ms**, porque está tudo na mesma fila.
- **No Grafana, enquanto o tráfego corre:** no gráfico "RTT das sondas", as 3 linhas juntas nos ~100 ms; em "Pacotes em fila", a fila do gargalo cheia; em "Descartes", o gargalo a deitar pacotes fora. Explicar: sem QoS, o VoIP espera na mesma fila que o bulk.

### 3. Ativar a cadeia (≈ 1 min)

```bash
sudo bash scripts/cadeia.sh ativar
sudo bash scripts/cadeia.sh estado
```

Mostrar as **4 VNFs ativas** e explicar que a cadeia se liga e desliga com um único script (orquestração). No Grafana, o painel "Estado da cadeia" passa a **ativa** (verde) no R2, no R3 e no R4.

### 4. Cada VNF em ação (≈ 2,5 min)

Correr o tráfego com o intruso e o monitor (esta corrida serve também para a secção 5):

```bash
sudo bash traffic/run.sh -t 30 --intruso --monitor --etiqueta demo_qos
```

- **Firewall (R1):** no fim, mostrar que as tentativas do Intruso (SSH, HTTP, iperf3) ficam **sem resposta**. Depois mostrar os contadores:

  ```bash
  sudo bash vnfs/firewall/estado.sh
  ```

- **Classificador (R2):** mostrar os pacotes marcados como EF, AF41 e BE:

  ```bash
  sudo bash vnfs/classifier/classifier.sh estado
  ```

- **Policer/HTB (R3):** mostrar as 3 classes do HTB e os contadores do `police`:

  ```bash
  sudo bash vnfs/policer/estado.sh
  ```

- **Monitor (R4):** bytes por classe à saída da cadeia, no formato do Prometheus. Provam que as marcas DSCP chegam ao fim:

  ```bash
  curl -s http://127.0.0.1:9101/metrics | grep qos_class_bytes
  ```

### 5. Resultado com QoS (≈ 1 min)

**Este é o momento principal do vídeo.** No Grafana, no gráfico "RTT das sondas" (escala logarítmica), comparar a corrida da secção 2 com a da secção 4:

- a linha verde (**EF, VoIP**) cai de ~100 ms para **menos de 1 ms**;
- o AF41 (vídeo) também cai; o BE (bulk) fica alto, porque é ele que espera;
- em "Débito por classe": o vídeo a ~5 Mbit/s, o VoIP garantido e o bulk com o que sobra;
- em "Descartes": o police do AF41 (vídeo acima do contrato) e já não o gargalo.

No resumo da corrida da secção 4, mostrar a **sonda EF abaixo de 1 ms** (contra cerca de 100 ms na secção 2) e o vídeo a 5 Mbit/s sem perda.

### 6. Resultados completos (≈ 1,5 min)

Mostrar o `rtt_percentis.png` e a `tabela.md` da experiência de 3 × 60 s:

- EF p50: 99 → **0,42 ms**;
- jitter do VoIP: 2,4 → **0,2 ms**;
- **0 descartes** no gargalo do R4 (eram 188 por repetição);
- **o compromisso:** o bulk perde cerca de 17 % do débito para dar prioridade ao VoIP e ao vídeo.

### 7. Fecho (≈ 30 s)

Mostrar a bateria de testes T01–T16 (`experiments/testes/`) e o repositório no GitHub (reprodutibilidade). Terminar com:

```bash
sudo bash scripts/cadeia.sh desativar
sudo bash monitoring/monitoring.sh desativar
```

## Dicas

- Gravar por secções e juntar no fim (OBS + Clipchamp, que vem com o Windows).
- Durante os 30 s do `run.sh`, falar por cima **a explicar os gráficos do Grafana**, que vão enchendo ao vivo, em vez de cortar.
- Não correr a experiência de 3 × 60 s no vídeo: mostrar os resultados que já estão no repositório.
- Se algum comando falhar no ensaio, confirmar o nome no `README.md`.
