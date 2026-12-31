"""Private, local passage retrieval. Only the native worker can change the index."""
import contextlib
import functools
import json
import os
from pathlib import Path
import re
import sqlite3
import sys
import uuid

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from setup_search import ASSETS, VERSION

# Change the index identity with the embedding weights, tokenizer or pooling.
INDEX_ID = "bge-cls-l2-f32-384-v1:" + ASSETS["bge.onnx"][1] + ":" + ASSETS["bge.json"][1]


class SearchError(ValueError):
    pass


class Encoder:
    """Use published ONNX graphs with the same tokenizer on both passes."""
    def __init__(self, directory):
        if str(directory / "lib") not in sys.path:
            sys.path.insert(0, str(directory / "lib"))
        import numpy as np
        import onnxruntime as ort
        from tokenizers import Tokenizer
        self.np = np
        self.tokens = Tokenizer.from_file(str(directory / "bge.json"))
        self.tokens.enable_padding()
        self.tokens.enable_truncation(max_length=512)
        options = ort.SessionOptions()
        options.intra_op_num_threads = 3
        options.inter_op_num_threads = 1
        self.embedder, self.ranker = [
            ort.InferenceSession(str(directory / name), options, providers=["CPUExecutionProvider"])
            for name in ("bge.onnx", "rank.onnx")
        ]

    def _batches(self, model, texts):
        for i in range(0, len(texts), 12):
            tokens = self.tokens.encode_batch(texts[i:i+12])
            inputs = {key: self.np.asarray([getattr(t, field) for t in tokens], dtype=self.np.int64)
                      for key, field in (("input_ids", "ids"), ("attention_mask", "attention_mask"),
                                         ("token_type_ids", "type_ids"))}
            yield model.run(None, inputs)[0]

    def encode(self, texts):
        np = self.np
        vectors = np.concatenate([batch[:, 0].copy() for batch in self._batches(self.embedder, texts)])
        vectors /= np.maximum(np.linalg.norm(vectors, axis=1, keepdims=True), 1e-12)
        return vectors.astype("<f4", copy=False)

    def score(self, query, texts):
        return self.np.concatenate(list(self._batches(self.ranker, [(query, text) for text in texts]))).reshape(-1)


@functools.lru_cache(maxsize=1)
def encoder(root):
    folder = root / VERSION
    if not (folder / ".ready").is_file():
        raise SearchError("Set up search in Knowledge first.")
    return Encoder(folder)


SCHEMA = """
CREATE TABLE IF NOT EXISTS metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS collections (
 id TEXT PRIMARY KEY, name TEXT UNIQUE COLLATE NOCASE NOT NULL, project TEXT UNIQUE);
CREATE TABLE IF NOT EXISTS files (
 id TEXT PRIMARY KEY, collection TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
 name TEXT NOT NULL, attachment TEXT NOT NULL, UNIQUE(collection, name COLLATE NOCASE));
CREATE TABLE IF NOT EXISTS parts (
 id INTEGER PRIMARY KEY, file TEXT NOT NULL REFERENCES files(id) ON DELETE CASCADE,
 page INTEGER, start INTEGER, body TEXT NOT NULL, vector BLOB NOT NULL);
CREATE INDEX IF NOT EXISTS by_file ON parts(file);
CREATE VIRTUAL TABLE IF NOT EXISTS terms USING fts5(body, tokenize='porter unicode61');
CREATE TRIGGER IF NOT EXISTS indexed AFTER INSERT ON parts BEGIN
 INSERT INTO terms(rowid,body) VALUES(new.id,new.body);
END;
CREATE TRIGGER IF NOT EXISTS removed AFTER DELETE ON parts BEGIN
 DELETE FROM terms WHERE rowid=old.id;
END;
"""


@contextlib.contextmanager
def database(root, *, memory=False, writable=False):
    folder = root / "Knowledge"
    path = folder / "Library.sqlite"
    if memory:
        db = sqlite3.connect(":memory:")
    else:
        if writable:
            folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        if folder.is_symlink() or path.is_symlink():
            raise SearchError("Check the Knowledge folder.")
        if not writable and not path.is_file():
            raise SearchError("Create a collection in Knowledge first.")
        db = sqlite3.connect(path.as_uri() + ("?mode=rwc" if writable else "?mode=ro"), uri=True, timeout=5)
    with contextlib.closing(db):
        db.row_factory = sqlite3.Row
        db.execute("PRAGMA foreign_keys=ON")
        db.execute("PRAGMA temp_store=MEMORY")
        if memory or writable:
            db.execute("PRAGMA secure_delete=ON")
            db.executescript(SCHEMA)
            db.execute("INSERT OR IGNORE INTO metadata VALUES('index',?)", (INDEX_ID,))
            db.commit()
            if not memory:
                path.chmod(0o600)
        with db:
            if not writable and not memory:
                db.execute("BEGIN")
            info = db.execute("SELECT value FROM metadata WHERE key='index'").fetchone()
            if not info or info[0] != INDEX_ID:
                raise SearchError("This library uses a different search model. Check your app version.")
            yield db


def catalog(db, allowed=None, *, public=False):
    result = []
    for row in db.execute("SELECT * FROM collections ORDER BY name COLLATE NOCASE"):
        if allowed is not None and row["id"] not in allowed:
            continue
        item = dict(id=row["id"], name=row["name"])
        if not public:
            item["project"] = row["project"]
            item["files"] = [dict(f) for f in db.execute(
                "SELECT f.id,f.name,count(p.id) AS passages FROM files f JOIN parts p ON p.file=f.id "
                "WHERE f.collection=? GROUP BY f.id ORDER BY f.name COLLATE NOCASE", (row["id"],))]
        result.append(item)
    return result


def insert(db, engine, collection, attachment, ranges):
    name, text = attachment["name"], attachment["text"]
    data = text.encode()
    if not name or len(name) > 512 or not data or len(data) > 384000 or not 1 <= len(ranges) <= 1600:
        raise SearchError("Choose a smaller file with readable text.")
    if db.execute("SELECT 1 FROM files WHERE collection=? AND name=? COLLATE NOCASE", (collection, name)).fetchone():
        raise SearchError("This file name is already in the collection. Remove the old file first.")
    passages = []
    for part in ranges:
        start, end = part["start"], part["end"]
        if not 0 <= start < end <= len(data) or end - start > 1200:
            raise SearchError("Check the text in this file.")
        snippet = data[start:end].decode()
        if snippet.strip():
            passages.append((part.get("page"), start, snippet))
    if not passages:
        raise SearchError("No text found. Check this file.")
    vectors = engine.encode([p[2] for p in passages])
    file_id = str(uuid.uuid4())
    db.execute("INSERT INTO files VALUES(?,?,?,?)", (file_id, collection, name, json.dumps(attachment)))
    db.executemany("INSERT INTO parts(file,page,start,body,vector) VALUES(?,?,?,?,?)",
                   ((file_id, *part, vec.tobytes()) for part, vec in zip(passages, vectors, strict=True)))


# Exact identifiers are constraints, not semantic synonyms. Never quietly
# substitute a nearby reference when a single code or year is requested.
IDENTIFIERS = re.compile(r"\b(?:(?:19|20)\d{2}|[A-Za-z]{1,12}-\d{2,16})\b")


def search(db, engine, collection, question, limit=5, *, exact=True):
    """Fuse the lexical and semantic rankings, then score query/passage pairs."""
    if not isinstance(question, str) or not question.strip() or len(question.encode()) > 4096:
        raise SearchError("Ask a question up to 4 KB long.")
    np = engine.np
    ids, vectors = [], []
    for row in db.execute("SELECT p.id,p.vector FROM parts p JOIN files f ON p.file=f.id "
                          "WHERE f.collection=? ORDER BY p.id", (collection,)):
        ids.append(row[0])
        vectors.append(np.frombuffer(row[1], dtype="<f4"))
    if not ids:
        raise SearchError("No files to search in this collection.")
    query = question.strip()
    vector = engine.encode(["Represent this sentence for searching relevant passages: " + query])[0]
    scores = np.stack(vectors) @ vector
    dense = [ids[i] for i in np.argsort(-scores, kind="stable")[:32]]
    terms = list(dict.fromkeys(re.findall(r"\w+", query.lower())))[:64]
    words = " OR ".join('"' + t + '"' for t in terms)
    sparse = [r[0] for r in db.execute(
        "SELECT p.id FROM terms JOIN parts p ON p.id=terms.rowid JOIN files f ON p.file=f.id "
        "WHERE terms MATCH ? AND f.collection=? ORDER BY bm25(terms),p.id LIMIT 32",
        (words, collection))] if words else []
    fused = {}
    for ranking in (dense, sparse):
        for n, key in enumerate(ranking):
            fused[key] = fused.get(key, 0) + 1 / (60 + n + 1)
    keys = sorted(fused, key=fused.get, reverse=True)[:20]
    candidates = [dict(db.execute(
        "SELECT f.id AS fileID,f.name,p.page,p.start,p.body AS text FROM parts p JOIN files f "
        "ON p.file=f.id WHERE p.id=? AND f.collection=?", (key, collection)).fetchone()) for key in keys]
    literals = set(IDENTIFIERS.findall(question.lower()))
    if exact and len(literals) == 1:
        literal = literals.pop()
        candidates = [item for item in candidates if literal in IDENTIFIERS.findall(item["text"].lower())]
        if not candidates:
            return []
    logits = engine.score(query, [r["text"] for r in candidates])
    hits = []
    seen = set()
    for i in np.argsort(-logits, kind="stable"):
        item = candidates[i]
        if item["text"] in seen:
            continue
        seen.add(item["text"])
        hits.append(item)
        if len(hits) >= limit:
            break
    return hits


def lookup(root, collection, query):
    with database(root) as db:
        return search(db, encoder(root), collection, query)


def handle(root, req):
    op = req["op"]
    if op == "list" and not (root / "Knowledge" / "Library.sqlite").exists():
        return {"collections": []}
    if op == "search":
        return {"hits": lookup(root, req["collection"], req["query"])}
    temp = op == "rank"
    with database(root, memory=temp, writable=op in ("create", "link", "remove", "delete", "add")) as db:
        cid = req.get("collection")
        if op == "create":
            name = req["name"].strip()
            if not 1 <= len(name) <= 80:
                raise SearchError("Choose a collection name up to 80 characters.")
            db.execute("INSERT INTO collections VALUES(?,?,NULL)", (str(uuid.uuid4()), name))
        elif op == "link":
            db.execute("UPDATE collections SET project=? WHERE id=?", (req.get("project"), cid))
        elif op == "delete":
            db.execute("DELETE FROM collections WHERE id=?", (cid,))
        elif op == "remove":
            db.execute("DELETE FROM files WHERE id=? AND collection=?", (req["file"], cid))
        elif op == "read":
            row = db.execute("SELECT attachment FROM files WHERE id=? AND collection=?", (req["file"], cid)).fetchone()
            if not row:
                raise SearchError("That file is no longer here.")
            return {"attachment": json.loads(row[0])}
        elif op in ("add", "rank"):
            if temp:
                cid = "scratch"
                db.execute("INSERT INTO collections VALUES(?,?,NULL)", (cid, cid))
            engine = encoder(root)
            for source in req["sources"]:
                insert(db, engine, cid, source["attachment"], source["parts"])
            if temp:
                return {"hits": search(db, engine, cid, req["query"], limit=8, exact=False)}
        elif op != "list":
            raise SearchError("Unknown library action.")
        return {"collections": catalog(db)}


if __name__ == "__main__":
    os.umask(0o077)
    os.environ["TOKENIZERS_PARALLELISM"] = "false"
    try:
        print(json.dumps(handle(Path(sys.argv[1]), json.load(sys.stdin)), ensure_ascii=False))
    except SearchError as exc:
        print(json.dumps({"error": str(exc)}))
    except sqlite3.IntegrityError:
        print(json.dumps({"error": "That name or project is already in use. Pick another one."}))
    except Exception:
        print(json.dumps({"error": "Couldn’t read the local search index. Check setup and free disk space."}))
