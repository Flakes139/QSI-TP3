# Vídeo: o que dizer em cada momento

Texto para ler (ou para legendas). Os números são os da gravação de 2026-12-17.
Não é preciso dizer tudo palavra a palavra: o importante está a **negrito**.

---

## 1. Topologia (CORE)

> "Este é o trabalho 3 de Qualidade de Serviço: QoS com funções de rede virtualizadas, emuladas no CORE."
>
> "À esquerda temos quatro PCs: um faz uma chamada de voz, outro envia vídeo, outro faz um download pesado, e o último é um intruso. À direita está o servidor."
>
> "No meio, os dados passam por quatro routers, e cada um tem uma função de rede, uma VNF. **O R1 é uma firewall, o R2 é um classificador, o R3 é um policer e escalonador, e o R4 é um monitor.** Entre o R4 e o servidor a ligação só tem **10 megabits**: é o gargalo, onde o tráfego todo compete."

## 2. `cadeia.sh estado` (sem QoS)

> "Começamos sem QoS. O estado mostra as quatro funções **inativas**: a rede só encaminha os pacotes, sem distinguir ninguém. No Grafana, o painel de cima também as mostra desligadas."

## 3. `run.sh -t 30` (sem QoS)

Enquanto corre:
> "Agora pomos os três tráfegos a correr ao mesmo tempo: voz a 100 kilobits, vídeo a 5 megabits e um download TCP que tenta usar tudo o que houver. Os três juntos pedem mais do que os 10 megabits do gargalo."
>
> "Em paralelo, três sondas medem o atraso de ida e volta de cada classe. No Grafana, o atraso está à volta dos **100 milissegundos**, e as três linhas estão por cima umas das outras: a voz espera exatamente o mesmo que o download."

Quando acabar, no resumo:
> "O resumo confirma: **voz, vídeo e download, todos com cerca de 100 milissegundos**. O vídeo perdeu 126 pacotes. Porquê? Há uma só fila no gargalo, o download enche-a, e quem chega depois — incluindo a voz — espera atrás dele. Para uma chamada, isto nota-se."

## 4. `cadeia.sh ativar`

> "Agora ligamos a cadeia, com **um único comando**. Este script entra em cada router e ativa a respetiva função, pela ordem: firewall, classificador, policer e monitor. Se alguma falhar, desliga as outras, para a rede não ficar a meio."

## 5. `cadeia.sh estado` (com QoS)

> "O estado confirma as **quatro funções ativas**, e no Grafana o painel de cima ficou **verde**."

## 6. `run.sh -t 30 --intruso --monitor` (com QoS)

Enquanto corre:
> "Repetimos exatamente o mesmo tráfego, e desta vez também o intruso a tentar aceder ao servidor."
>
> "Olhem para o gráfico: **a voz, a verde, e o vídeo, a azul, caíram de 100 milissegundos para menos de 1**. O download, a laranja, continua alto. É de propósito: o download é o menos sensível ao atraso, por isso é ele que espera."

Quando acabar, no resumo:
> "Os números: a **voz passou de 100 para 0,4 milissegundos**, e o jitter de 1,1 para 0,05. O **vídeo também ficou em 0,4 milissegundos e sem perdas**, quando antes perdia 126 pacotes. O download desceu para cerca de 74 milissegundos e mantém quase 5 megabits."
>
> "O **intruso: 6 tentativas, 6 bloqueadas**. E o tbf do gargalo teve **0 descartes**: o R3 já organiza o tráfego antes de chegar ao gargalo."

## 7. `vnfs/firewall/estado.sh`

> "A firewall do R1. Estes contadores mostram tudo o que veio do intruso, o 10.0.1.13: tentativas de **SSH, HTTP e iperf, todas descartadas**. Os três PCs legítimos só podem usar as portas dos seus serviços, e a regra de fim descarta tudo o resto."

## 8. `vnfs/classifier/classifier.sh estado`

> "O classificador do R2. Cada pacote passa por um pequeno programa em Python que vê a porta de destino e escreve a classe no cabeçalho IP, no campo **DSCP**: **46 para a voz, 34 para o vídeo, 0 para o resto**."
>
> "Aqui vemos as contagens: cerca de 3 mil pacotes de voz e 16 mil de vídeo marcados, **sem erros**, e cada pacote demora em média **cerca de 30 microssegundos** a classificar."

## 9. `vnfs/policer/estado.sh`

> "O policer e escalonador do R3. São **três filas com prioridades**: a 1:10 é a voz, a 1:20 o vídeo e a 1:30 o download."
>
> "A voz tem prioridade máxima e sai sempre primeiro. O vídeo tem um **limite de 5,3 megabits**: se passar disso, o policer descarta o excesso, para não roubar a banda dos outros. Desta vez o vídeo cumpriu, por isso não houve descartes."
>
> "Os únicos descartes, 46, foram no **download**, e é o que queremos: o TCP percebe as perdas e abranda sozinho, sem prejudicar a voz nem o vídeo."

## 10. `curl ... | grep qos_class_bytes`

> "Por fim, o monitor do R4: conta os bytes de cada classe à saída, no formato do **Prometheus**, que é de onde vêm os gráficos do Grafana. Ver voz, vídeo e download separados aqui prova que **as marcas do classificador chegam até ao fim da cadeia**."

## 11. Grafana (fecho)

> "Resumindo, no mesmo gráfico: **sem QoS, a voz esperava 100 milissegundos atrás de um download; com a nossa cadeia, fica abaixo de 1 milissegundo**. O preço é o download esperar um pouco mais, que é o tráfego que menos sofre com isso."
>
> "Repetimos esta experiência três vezes, um minuto cada, e os resultados estão no relatório. Obrigado."
