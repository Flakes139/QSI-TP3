#!/usr/bin/env python3
# =============================================================================
# test_analisar.py — Teste do analysis/analisar.py sobre dados fictícios (passo 8)
#
# Corre em qualquer máquina com Python 3.7+ (Windows ou VM), fora do CORE:
#     python3 -m unittest discover -s analysis/tests -v
# Gera a fixture (gerar_dados.py) numa pasta temporária e verifica os CSV,
# o modo comparação e, se o matplotlib estiver instalado, os PNG.
# =============================================================================

import csv
import importlib.util
import os
import sys
import tempfile
import unittest

AQUI = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, AQUI)
sys.path.insert(0, os.path.dirname(AQUI))
import gerar_dados  # noqa: E402
import analisar     # noqa: E402

TEM_MPL = importlib.util.find_spec("matplotlib") is not None
PNGS = ["debito_tempo.png", "rtt_tempo.png", "rtt_cdf.png", "perda_jitter.png", "debito_classes.png",
        "rtt_percentis.png"]


def linhas(caminho):
    with open(caminho, encoding="utf-8", newline="") as fh:
        return list(csv.DictReader(fh))


class TesteAnalise(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        gerar_dados.main(cls.tmp.name)
        cls.base = os.path.join(cls.tmp.name, "baseline")
        cls.pasta_run = os.path.join(cls.tmp.name, "run")

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def test_baseline(self):
        out = os.path.join(self.tmp.name, "a_base")
        self.assertEqual(analisar.main([self.base, "-o", out]), 0)
        rc = linhas(os.path.join(out, "resumo_classes.csv"))
        self.assertEqual(len(rc), 6)                                  # 2 repetições x 3 classes
        voip = [r for r in rc if r["classe"] == "voip"]
        self.assertAlmostEqual(float(voip[0]["perda_pct"]), 2.0)
        self.assertEqual(len(linhas(os.path.join(out, "resumo_sondas.csv"))), 6)
        se = linhas(os.path.join(out, "series_iperf.csv"))
        self.assertEqual(len([r for r in se if r["classe"] == "bulk" and r["repeticao"] == "r1"]), 27)
        # o VoIP começa 5 s depois do bulk: primeiro intervalo acaba em t = 6 s
        v1 = [r for r in se if r["classe"] == "voip" and r["repeticao"] == "r1"]
        self.assertAlmostEqual(float(v1[0]["t_s"]), 6.0)
        rp = linhas(os.path.join(out, "rtt_pacotes.csv"))
        self.assertEqual(len(rp), 2 * 3 * 400)
        self.assertTrue(any(r["perdido"] == "1" and r["rtt_ms"] == "" for r in rp))
        tb = linhas(os.path.join(out, "tbf.csv"))
        self.assertEqual([int(r["descartados"]) for r in tb], [150, 170])
        ag = linhas(os.path.join(out, "agregado.csv"))
        self.assertTrue(any(r["grupo"] == "voip" and r["metrica"] == "perda_pct" and r["n"] == "2" for r in ag))
        for p in PNGS:
            self.assertEqual(os.path.isfile(os.path.join(out, p)), TEM_MPL, p)

    def test_run_omissao(self):
        self.assertEqual(analisar.main([self.pasta_run]), 0)
        out = os.path.join(self.pasta_run, "analise")
        self.assertEqual(len(linhas(os.path.join(out, "resumo_classes.csv"))), 3)
        self.assertFalse(os.path.exists(os.path.join(out, "tbf.csv")))

    def test_comparar(self):
        out = os.path.join(self.tmp.name, "comp")
        self.assertEqual(analisar.main(["--comparar", "baseline=" + self.base, "cadeia=" + self.pasta_run, "-o", out]), 0)
        rc = linhas(os.path.join(out, "resumo_classes.csv"))
        self.assertEqual(sorted({r["experiencia"] for r in rc}), ["baseline", "cadeia"])
        for p in PNGS:
            self.assertEqual(os.path.isfile(os.path.join(out, p)), TEM_MPL, p)

    def test_tabela_qos(self):
        # passo 18: scripts/comparar_qos.py (usa scripts/baseline_resumo.py) com a fixture "run" como QoS
        import shutil
        sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(AQUI)), "scripts"))
        import comparar_qos
        qos = os.path.join(self.tmp.name, "qos")
        shutil.copytree(self.pasta_run, os.path.join(qos, "r1"))
        with open(os.path.join(qos, "meta.txt"), "w", encoding="utf-8") as fh:
            fh.write("Modo:           qos\nDuração:        20 s por repetição\n")
        out = os.path.join(self.tmp.name, "tabela.md")
        self.assertEqual(comparar_qos.main([self.base, qos, "-o", out]), 0)
        with open(out, encoding="utf-8") as fh:
            txt = fh.read()
        self.assertIn("| Sonda EF | RTT p95 | ms |", txt)
        self.assertIn("| R4 tbf (gargalo) |", txt)
        self.assertEqual(comparar_qos.main([self.base, os.path.join(self.tmp.name, "vazia_qos")]), 2)

    def test_sem_graficos_e_erros(self):
        out = os.path.join(self.tmp.name, "sg")
        self.assertEqual(analisar.main([self.pasta_run, "-o", out, "--sem-graficos"]), 0)
        self.assertFalse(os.path.exists(os.path.join(out, "rtt_cdf.png")))
        vazia = os.path.join(self.tmp.name, "vazia")
        os.makedirs(vazia)
        self.assertEqual(analisar.main([vazia]), 1)
        self.assertEqual(analisar.main([]), 2)
        self.assertEqual(analisar.main(["--comparar", "sem_igual"]), 2)


if __name__ == "__main__":
    unittest.main()
