# Guião do vídeo de demonstração (TP3)

Duração alvo: **cerca de 8 minutos** (o enunciado pede 5 a 10). Gravar o ecrã inteiro da VM com o OBS Studio.
Publicar no YouTube como **"Não listado"** e pôr o link nos dois marcadores `LINK DO VÍDEO` de `docs/relatorio.typ`.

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
4. Deixar abertos `experiments/qos/20261216_181241/comparacao/rtt_percentis.png` e `comparacao/tabela.md`.
5. Fazer um ensaio completo sem gravar.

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

### 3. Ativar a cadeia (≈ 1 min)

```bash
sudo bash scripts/cadeia.sh ativar
sudo bash scripts/cadeia.sh estado
```

Mostrar as **4 VNFs ativas** e explicar que a cadeia se liga e desliga com um único script (orquestração).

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

No resumo da corrida da secção 4, mostrar a **sonda EF abaixo de 1 ms** (contra cerca de 100 ms na secção 2) e o vídeo a 5 Mbit/s sem perda.

### 6. Resultados completos (≈ 1,5 min)

Mostrar o `rtt_percentis.png` e a `tabela.md` da experiência de 3 × 60 s:

- EF p50: 99 → **0,42 ms**;
- jitter do VoIP: 2,4 → **0,2 ms**;
- **0 descartes** no gargalo do R4 (eram 188 por repetição);
- **o compromisso:** o bulk perde cerca de 17 % do débito para dar prioridade ao VoIP e ao vídeo.

### 7. Fecho (≈ 30 s)

Mostrar a bateria de testes T01–T15 (`experiments/testes/`) e o repositório no GitHub (reprodutibilidade). Terminar com:

```bash
sudo bash scripts/cadeia.sh desativar
```

## Dicas

- Gravar por secções e juntar no fim (OBS + Clipchamp, que vem com o Windows).
- Durante os 30 s do `run.sh`, falar por cima ou cortar essa parte na edição.
- Não correr a experiência de 3 × 60 s no vídeo: mostrar os resultados que já estão no repositório.
- Se algum comando falhar no ensaio, confirmar o nome no `README.md`.
