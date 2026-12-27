"""Sincronizzazione completa lista <-> Alexa, con un'Alexa finta e un database temporaneo.
Uso: python3 test/alexa_sync_completa_test.py
"""
import asyncio, sqlite3, sys, tempfile, unittest
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "scripts" / "alexa_lista"))
import sync_completa  # noqa: E402

CFG = {"sigla": "SHOP", "gruppo": 48, "topic": 0}


class AlexaFinta:
    def __init__(self):
        self.voci, self.n, self.chiamate, self.perde_aggiunte = {}, 0, [], False

    def metti(self, nome, stato="ACTIVE"):
        self.n += 1
        self.voci[f"a{self.n}"] = {"itemId": f"a{self.n}", "itemName": nome, "itemStatus": stato, "version": 1}
        return f"a{self.n}"

    def lettura(self):
        return {"itemInfoList": [dict(v) for v in self.voci.values()]}

    def attive(self):
        return sorted(v["itemName"] for v in self.voci.values() if v["itemStatus"] == "ACTIVE")

    async def __call__(self, metodo, percorso, corpo=None):
        self.chiamate.append(metodo)
        if percorso.endswith("/items") and metodo == "POST":
            if not self.perde_aggiunte:
                self.metti(corpo["items"][0]["itemName"])
        elif "/items/fetch" in percorso:
            return self.lettura()
        elif metodo == "DELETE":
            del self.voci[percorso.split("/")[-1].split("?")[0]]
        elif metodo == "PUT":
            self.voci[percorso.split("/")[-1].split("?")[0]]["itemName"] = corpo["itemAttributesToUpdate"][0]["value"]
        return {}


class SyncCompleta(unittest.TestCase):
    def setUp(self):
        self.cartella = tempfile.TemporaryDirectory()
        self.db = Path(self.cartella.name) / "spesa.db"
        self.sql("CREATE TABLE items (id INTEGER PRIMARY KEY, gruppo_id INT, topic_id INT, nome TEXT, comprato TEXT, "
                 "deleted INT NOT NULL DEFAULT 0)")
        self.alexa, self.stato, self.api_su = AlexaFinta(), {}, True

    def tearDown(self):
        self.cartella.cleanup()

    def sql(self, q, p=()):
        con = sqlite3.connect(self.db)
        con.execute(q, p)
        con.commit()
        con.close()

    def nostro(self, id_, nome, gruppo=48, comprato="", deleted=0):
        self.sql("INSERT INTO items VALUES (?, ?, 0, ?, ?, ?)", (id_, gruppo, nome, comprato, deleted))

    def noi(self, azione, id_):
        if self.api_su:
            self.sql("UPDATE items SET " + ("deleted = 1" if azione == "cancella" else "comprato = 'AX'") + " WHERE id = ?", (id_,))
        return self.api_su

    def valore(self, id_, campo):
        con = sqlite3.connect(self.db)
        riga = con.execute(f"SELECT {campo} FROM items WHERE id = ?", (id_,)).fetchone()
        con.close()
        return riga[0]

    def giro(self, cfg=CFG, dry=False):
        sync_completa.aggancia(self.db, cfg, self.alexa.lettura()["itemInfoList"], self.stato, lambda m: None, dry)
        asyncio.run(sync_completa.sincronizza(self.alexa, self.noi, self.db, cfg, "L", self.alexa.lettura(), self.stato,
                                              lambda s: None, lambda m: None, dry))

    def test_solo_le_voci_attive_della_lista_scelta(self):
        self.nostro(1, "pane & Forno")
        self.nostro(2, "uova", comprato="123")
        self.nostro(3, "vino", deleted=1)
        self.nostro(4, "sale", gruppo=17)
        self.nostro(5, "__preferiti__ & config")
        self.giro()
        self.giro()
        self.assertEqual(self.alexa.attive(), ["pane"])
        self.assertEqual(len(self.alexa.voci), 1)

    def test_comprato_toglie_e_decomprato_rimette(self):
        self.nostro(1, "latte")
        self.giro()
        self.sql("UPDATE items SET comprato = '1'")
        self.giro()
        self.assertEqual(self.alexa.voci, {})
        self.sql("UPDATE items SET comprato = ''")
        self.giro()
        self.assertEqual(self.alexa.attive(), ["latte"])

    def test_voce_gia_presente_non_si_raddoppia(self):
        self.alexa.metti("Latte")
        self.nostro(1, "latte")
        self.giro()
        self.assertEqual(len(self.alexa.voci), 1)

    def ids(self):
        return {v["itemName"]: i for i, v in self.alexa.voci.items()}

    def test_tolta_su_alexa_si_cancella_da_noi_alla_seconda_lettura(self):
        self.nostro(1, "latte")
        self.giro()
        del self.alexa.voci[self.ids()["latte"]]
        self.giro()
        self.assertEqual(self.valore(1, "deleted"), 0)
        self.giro()
        self.giro()
        self.assertEqual(self.valore(1, "deleted"), 1)
        self.assertEqual(self.alexa.attive(), [])

    def test_spuntata_su_alexa_diventa_comprata(self):
        self.nostro(1, "pane")
        self.giro()
        self.alexa.voci[self.ids()["pane"]]["itemStatus"] = "COMPLETE"
        self.giro()
        self.giro()
        self.assertEqual(self.valore(1, "comprato"), "AX")
        self.assertEqual(self.alexa.voci, {})

    def test_api_giu_non_perde_la_rimozione(self):
        self.nostro(1, "latte")
        self.giro()
        del self.alexa.voci[self.ids()["latte"]]
        self.api_su = False
        self.giro()
        self.giro()
        self.assertEqual(self.alexa.attive(), [])  # non rimessa
        self.api_su = True
        self.giro()
        self.assertEqual(self.valore(1, "deleted"), 1)

    def test_lista_di_colpo_vuota_non_cancella(self):
        for i, n in enumerate(["a", "b", "c"], 1):
            self.nostro(i, n)
        self.giro()
        self.alexa.voci.clear()
        for _ in range(3):
            self.giro()
        self.assertEqual([self.valore(i, "deleted") for i in (1, 2, 3)], [0, 0, 0])

    def test_rinomina(self):
        self.nostro(1, "latte")
        self.giro()
        self.sql("UPDATE items SET nome = 'latte intero'")
        self.giro()
        self.assertEqual(self.alexa.attive(), ["latte intero"])

    def test_cambio_di_destinazione(self):
        self.nostro(1, "latte")
        self.nostro(2, "chiodi", gruppo=17)
        self.giro()
        self.giro({**CFG, "gruppo": 17})
        self.assertEqual(self.alexa.attive(), ["chiodi"])
        self.giro()
        self.assertEqual(self.alexa.attive(), ["latte"])

    def test_aggiunta_non_ritrovata_non_si_ripete(self):
        self.nostro(1, "latte")
        self.alexa.perde_aggiunte = True
        self.giro()
        self.giro()
        self.assertEqual(self.alexa.chiamate.count("POST"), 2)  # una aggiunta e una rilettura

    def test_prova_a_vuoto_non_scrive(self):
        self.alexa.metti("vecchia")
        self.nostro(1, "latte")
        self.giro(dry=True)
        self.assertEqual(self.alexa.chiamate, [])

    def test_limite_di_cento(self):
        for i in range(105):
            self.nostro(i + 1, f"articolo {i}")
        self.giro()
        self.assertEqual(len(self.alexa.voci), 100)

    def test_rollback_toglie_solo_le_esportate(self):
        di_alexa = self.alexa.metti("uova")
        self.stato[di_alexa] = {"nostro": 1, "nome": "uova", "sync": "ACTIVE", "lista": "SHOP"}
        self.nostro(1, "uova")
        self.nostro(2, "latte")
        self.giro()
        asyncio.run(sync_completa.annulla(self.alexa, CFG, "L", self.alexa.lettura(), self.stato,
                                          lambda s: None, lambda m: None))
        self.assertEqual(self.alexa.attive(), ["uova"])
        self.assertEqual(list(self.stato), [di_alexa])


if __name__ == "__main__":
    unittest.main()
