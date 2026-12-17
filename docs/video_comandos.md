# Comandos do vídeo (copiar e colar)

## Antes de gravar

CORE: Start e esperar 40 s.

```bash
cd /home/core/QSI-TP3
```

```bash
sudo bash scripts/bottleneck.sh
```

```bash
sudo bash scripts/check_connectivity.sh --no-save
```

```bash
sudo bash monitoring/monitoring.sh ativar
```

Firefox: `http://localhost:3000/d/qsi-qos?from=now-5m&to=now&kiosk`

## Gravar

1. Mostrar a topologia no CORE (15 s)

2.
```bash
sudo bash scripts/cadeia.sh estado
```

3.
```bash
sudo bash traffic/run.sh -t 30
```

4.
```bash
sudo bash scripts/cadeia.sh ativar
```

5.
```bash
sudo bash scripts/cadeia.sh estado
```

6.
```bash
sudo bash traffic/run.sh -t 30 --intruso --monitor
```

7.
```bash
sudo bash vnfs/firewall/estado.sh
```

8.
```bash
sudo bash vnfs/classifier/classifier.sh estado
```

9.
```bash
sudo bash vnfs/policer/estado.sh
```

10.
```bash
curl -s http://127.0.0.1:9101/metrics | grep qos_class_bytes
```

11. Voltar ao Grafana (10 s)

## Depois de gravar

```bash
sudo bash scripts/cadeia.sh desativar
```

```bash
sudo bash monitoring/monitoring.sh desativar
```
