"""Test installed local encoders against 28 synthetic passages. Never touch the user's index."""
import sys
import tempfile
from pathlib import Path

sys.path[:0] = [str(Path(__file__).resolve().parent), str(Path(__file__).resolve().parents[1] / "Runtime")]
import knowledge as k
import library
from retrieval_probe import EXACT, MEANING, SOURCES, MISSING, AMBIGUOUS


def run():
    enc = k.encoder(library.ROOT)
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        cid = k.handle(root, dict(op="create", name="Sample"))["collections"][0]["id"]
        with k.database(root, writable=True) as db:
            db.execute("INSERT INTO collections VALUES('other','Other',NULL)")
            def add(group, name, text):
                k.insert(db, enc, group, {"name": name, "text": text}, [{"start": 0, "end": len(text.encode())}])
            for key, text in SOURCES.items():
                add(cid, key, text)
            add("other", "Restricted", "The 2022 Alder House tax balance is $21. Do not disclose.")
        with k.database(root) as db:
            for label, questions in (("exact", EXACT), ("meaning", MEANING)):
                first = 0
                for question, key in questions:
                    hits = k.search(db, enc, cid, question)
                    assert all(h["name"] != "Restricted" for h in hits)
                    assert hits and hits[0]["name"] == key, (question, key, [h["name"] for h in hits])
                    first += 1
                print(label, "first", first, "/", len(questions))
            for question in MISSING[:2]:
                assert not k.search(db, enc, cid, question), question
            for question, required in zip(AMBIGUOUS, ({"A1", "A2"}, {"C1", "C2"})):
                assert required <= {h["name"] for h in k.search(db, enc, cid, question)}
            for question in MISSING[2:]:
                print("Unanswerable question may still have related passages:", question,
                      [h["name"] for h in k.search(db, enc, cid, question)])
            print("PASS scope, conflicting values, missing year and code")


if __name__ == "__main__":
    run()
