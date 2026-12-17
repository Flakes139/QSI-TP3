# Vídeo de demonstração: passo a passo

O vídeo mostra o sistema a funcionar: **sem a cadeia (o problema) → ligar a cadeia → a voz passa de ~100 ms para < 1 ms**, e depois cada VNF a fazer a sua parte. Duração: ~5–6 min.

Gravar no Mac com **Cmd + Shift + 5**. Sem voz: Opções → Microfone: **Nenhum** (as legendas são postas depois). Com voz: Opções → microfone do Mac, e ler o texto da coluna "Dizer".

## Antes de gravar

1. CORE: abrir `tp3_topologia.imn`, carregar em **Start** e esperar **40 s**.
2. No terminal da VM (fora dos nós):

```bash
cd /home/core/QSI-TP3
sudo bash scripts/bottleneck.sh
sudo bash scripts/check_connectivity.sh --no-save      # tem de dar 0 FALHA
sudo bash monitoring/monitoring.sh ativar
```

3. Firefox da VM: `http://localhost:3000/d/qsi-qos?from=now-5m&to=now&kiosk`
4. Pôr o Firefox e o terminal **lado a lado**; letra do terminal grande (Ctrl + `+`).

## Gravar (tudo seguido, sem parar)

| # | Comando / ação | Esperar / ver | Dizer (só se gravar com voz) |
|---|---|---|---|
| 1 | Mostrar a topologia no CORE | **15 s** parado | "Este é o TP3 de QoS com VNFs no CORE. Três tráfegos — voz, vídeo e um download — partilham uma ligação de 10 megabits no R4. Pusemos uma cadeia de quatro funções de rede: no R1 uma firewall, no R2 um classificador, no R3 um policer e escalonador, e no R4 um monitor." |
| 2 | `sudo bash scripts/cadeia.sh estado` | **5 s**: VNFs desligadas | "Primeiro, sem QoS: as funções estão todas desligadas." |
| 3 | `sudo bash traffic/run.sh -t 30` | **~40 s**, até acabar. No Grafana: as 3 linhas do RTT juntas a ~100 ms, fila do gargalo cheia | "Pomos a voz, o vídeo e o download a correr. No gráfico do atraso, as três classes estão à volta dos 100 milissegundos: a voz espera tanto como o download, porque há uma só fila e o download enche-a. Aqui em baixo vê-se a fila cheia e os descartes no gargalo." |
| 4 | `sudo bash scripts/cadeia.sh ativar` | até acabar (~10–20 s) | "Agora ligamos a cadeia com um único comando, que ativa cada função no router certo." |
| 5 | `sudo bash scripts/cadeia.sh estado` | **5 s**: 4 VNFs ativas; painel "Estado da cadeia" verde | "As quatro funções estão ativas, e o painel confirma." |
| 6 | `sudo bash traffic/run.sh -t 30 --intruso --monitor` | **~40 s**, até acabar. No Grafana: **a linha verde (voz) cai para < 1 ms**; o BE fica alto | "Repetimos o mesmo tráfego, agora também com um intruso. A linha verde, que é a voz, caiu de 100 milissegundos para menos de 1. O download, a laranja, continua alto: é ele que agora espera, por ser o menos prioritário. No débito, o vídeo tem os seus 5 megabits." |
| 7 | `sudo bash vnfs/firewall/estado.sh` | **8 s** | "A firewall descartou todas as tentativas do intruso — SSH, HTTP, iperf — e deixou passar os PCs legítimos." |
| 8 | `sudo bash vnfs/classifier/classifier.sh estado` | **8 s** | "O classificador marcou cada pacote com o DSCP: 46 para a voz, 34 para o vídeo, 0 para o resto." |
| 9 | `sudo bash vnfs/policer/estado.sh` | **8 s** | "O policer tem três filas com prioridades: a voz sai sempre primeiro, e o vídeo acima do contratado é descartado aqui." |
| 10 | `curl -s http://127.0.0.1:9101/metrics \| grep qos_class_bytes` | **8 s** | "O monitor, à saída, conta os bytes de cada classe no formato do Prometheus: as marcas chegam ao fim da cadeia." |
| 11 | Voltar ao Grafana | **10 s**: antes e depois no mesmo gráfico | "Resumindo: sem QoS a voz esperava 100 milissegundos atrás de um download; com a nossa cadeia fica abaixo de 1 milissegundo. Repetimos a experiência três vezes e os resultados estão no relatório. Obrigado." |

**Não parar a gravação nem desligar o Grafana entre o passo 2 e o 11**: o gráfico tem de mostrar o antes e o depois juntos. Se um comando falhar, corrigir e continuar; anotar o minuto para cortar depois.

## Parar de gravar e desligar

```bash
sudo bash scripts/cadeia.sh desativar
sudo bash monitoring/monitoring.sh desativar
```

## Depois

1. **Sem voz:** pôr o vídeo na pasta do projeto; as legendas são acrescentadas depois (ffmpeg).
2. YouTube: carregar como **"Não listado"** e copiar o link.
3. Pôr o link nos dois marcadores `LINK DO VÍDEO` de `relatorio/relatorio.typ` e correr `typst compile relatorio/relatorio.typ`.
