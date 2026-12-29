"""Local retrieval study with synthetic pre-split passages only. No user documents or servers."""
import argparse
import json
from pathlib import Path
import re
import sqlite3
import subprocess
import sys

import numpy as np

# A stable label maps to one source location. Every record is fictional.
SOURCES = {
    "A1": "Alder House | 2024 | Annual statement | Tax assessed $2,610 | Payments $400 | Balance due $2,210.",
    "A2": "Alder House | 2025 | Annual statement | Tax assessed $2,740 | Payments $600 | Balance due $2,140.",
    "A3": "Alder House | 2025 | Estimated property value $208,000. The tax rate is printed separately.",
    "B1": "Birch House | 2025 | Annual statement | Tax assessed $2,740 | Payments $300 | Balance due $2,440.",
    "A4": "Alder House | 2025 | Annual sewer fee | Balance due $380. Do not include property tax.",
    "I1": "Parts register | Code ZX-018 | pump seal | Order quantity 45 | Delivered 41.",
    "I2": "Parts register | Code ZX-081 | pump seal | Order quantity 25 | Delivered 22.",
    "I3": "Parts register | Code ZX-180 | fuel filter | Order quantity 99 | Delivered 82.",
    "R1": "Warehouse 2025 | Branch Denver | Color Red | Quantity 17.",
    "R2": "Warehouse 2025 | Branch Denver | Color Blue | Quantity 65.",
    "R3": "Warehouse 2024 | Branch Denver | Color Red | Quantity 11.",
    "R4": "Warehouse 2025 | Branch Boston | Color Red | Quantity 81.",
    "S1": "To return a purchase, send it back within thirty days for a refund.",
    "S2": "A lost staff badge must be reported to the security desk in the main lobby.",
    "S3": "Invoices are payable by bank transfer or check. Cash payments are prohibited.",
    "S4": "If you forget your password, click the reset link on the sign-in screen.",
    "S5": "Our reception office is closed on weekends. It reopens Monday at nine.",
    "S6": "Free parking for visitors is located behind the north entrance.",
    "S7": "The courier delivers packages every afternoon at three.",
    "S8": "Dogs are welcome in the garden. All animals must stay outside the dining room.",
    "S9": "For damaged deliveries send a photo to support before requesting replacement parts.",
    "S10": "Replacement parking permits cost $25. Pay the security desk by card.",
    "S11": "The cafeteria serves a hot breakfast from seven to nine on weekdays.",
    "S12": "The emergency telephone is in the main lobby near the security desk.",
    "S13": "Visitors must sign the entry log at reception and wear a temporary badge.",
    "S14": "Refunds take three business days to appear on your card after approval.",
    "C1": "Maple project | Revision A | The kickoff is June 10.",
    "C2": "Maple project | Revision B | The kickoff is June 19.",
}
# No tuning or training on these examples. A hit requires the correct row, not just its file.
EXACT = [
    ("What property tax balance is due for Alder House in 2025?", "A2"),
    ("What did Alder House owe in property tax for 2024?", "A1"),
    ("How much tax was assessed for Birch House in 2025?", "B1"),
    ("What is the 2025 sewer fee at Alder House?", "A4"),
    ("How many ZX-081 seals arrived?", "I2"),
    ("ZX-018 order quantity?", "I1"),
    ("How many red items in Denver in 2024?", "R3"),
    ("Boston branch red quantity 2025?", "R4"),
]
MEANING = [
    ("How long do I have to send an item back?", "S1"),
    ("My employee ID went missing. Who should I tell?", "S2"),
    ("Which payment methods do you accept for bills?", "S3"),
    ("I cannot remember my login credentials. How do I get back in?", "S4"),
    ("Can I visit the front desk on a Saturday?", "S5"),
    ("Where can guests leave their cars without paying?", "S6"),
    ("What time does the parcel drop off happen?", "S7"),
    ("Can I bring my puppy inside while I eat?", "S8"),
]
MISSING = ["What was the 2022 Alder House tax balance?", "How many ZX-999 seals arrived?",
           "What is the price of a flight to Tokyo?", "What is the security desk phone number?"]
AMBIGUOUS = ["What is the Alder House tax balance?", "When is the Maple project kickoff?"]
QUESTIONS = [q for q, _ in EXACT + MEANING] + MISSING + AMBIGUOUS
KEYS = list(SOURCES)
TEXT = list(SOURCES.values())


def keywords(text=TEXT, keys=KEYS, questions=QUESTIONS):
    words = set("what how where which who when can was are for in at on i it have a an to do does did their is the of my me you while".split())
    db = sqlite3.connect(":memory:")
    db.execute("CREATE VIRTUAL TABLE docs USING fts5(body, tokenize='porter unicode61')")
    db.executemany("INSERT INTO docs(rowid,body) VALUES(?,?)", enumerate(text, 1))
    def search(question):
        query = " OR ".join('"' + token + '"' for token in sorted(set(re.findall("[a-z0-9]+", question.lower())) - words))
        if not query:
            return []
        rows = db.execute("SELECT rowid FROM docs WHERE docs MATCH ? ORDER BY bm25(docs), rowid LIMIT 8", [query])
        return [keys[index-1] for index, in rows]
    result = [search(q) for q in questions]
    db.close()
    return result


def apple():
    source = """
    import Foundation
    import NaturalLanguage
    guard let e = NLEmbedding.sentenceEmbedding(for: .english) else { exit(3) }
    let data = FileHandle.standardInput.readDataToEndOfFile()
    let texts = try JSONDecoder().decode([String].self, from: data)
    let v = texts.compactMap { e.vector(for: $0) }
    FileHandle.standardOutput.write(try JSONEncoder().encode(v))
    """
    proc = subprocess.run(["swift", "-e", source], input=json.dumps(TEXT + QUESTIONS).encode(), stdout=subprocess.PIPE)
    if proc.returncode == 3:
        return None
    proc.check_returncode()
    return np.asarray(json.loads(proc.stdout))


def dense(v):
    assert len(v) == len(TEXT) + len(QUESTIONS)
    v = v / np.linalg.norm(v, axis=1, keepdims=True)
    scores = v[len(TEXT):] @ v[:len(TEXT)].T
    return [[KEYS[i] for i in np.argsort(-row, kind="stable")[:8]] for row in scores]


def fuse(lexical, semantic):
    def combine(first, second):
        scores = {}
        for ranking in (first, second):
            for rank, key in enumerate(ranking, 1):
                scores[key] = scores.get(key, 0) + 1 / (60 + rank)
        return sorted(scores, key=scores.get, reverse=True)
    return [combine(a, b) for a, b in zip(lexical, semantic)]


def constrain(rankings):
    # Demonstration of a hard filter on explicit years and item IDs.
    def anchors(s):
        return set(re.findall(r"\b(?:[A-Z]{2}-\d{3}|20\d\d)\b", s.upper()))
    return [[key for key in ranking if anchors(q) <= anchors(SOURCES[key])]
            for q, ranking in zip(QUESTIONS, rankings)]


def report(name, rankings):
    def hits(group, start, limit):
        return sum(key in rankings[i][:limit] for i, (_, key) in enumerate(group, start))
    print(name, "exact@1", hits(EXACT, 0, 1), "meaning@1", hits(MEANING, len(EXACT), 1),
          "all@3", hits(EXACT + MEANING, 0, 3),
          "missing with candidates", sum(bool(r) for r in rankings[16:20]))
    print("  misses at 1", [(i+1, target, rankings[i][:1]) for i, (_, target) in enumerate(EXACT + MEANING)
                             if target not in rankings[i][:1]])


def answers(rankings, model, quote):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Runtime"))
    from inference import Runner
    from training_quality import read_reply
    runner = Runner(model, None)
    for question, ranking in zip(QUESTIONS, rankings):
        if not ranking:
            print(question, "=> no eligible row")
            continue
        refs = "\n".join(f"[{key}] {SOURCES[key]}" for key in ranking[:3])
        prompt = ("Use only the evidence below. If the answer is missing, say 'Not found'. "
                  "If several answers fit, ask which one. Copy amounts exactly. "
                  "Give a short answer followed by the matching source label in brackets.\n"
                  + refs + "\nQuestion: " + question)
        if quote:
            prompt = (f"Document excerpts:\n{refs}\n\nQuestion: {question}\n"
                      "Copy the shortest phrase that answers the question exactly as written in one excerpt. "
                      "Keep the field name with any number. If the details are missing write UNKNOWN. "
                      "If two different answers are possible write CLARIFY. Reply with just the phrase or one word.")
        tokens = runner.prepare([{"role": "user", "content": prompt}], 96)
        text, status = read_reply(runner.generate(tokens, 96))
        if quote:
            # Source links come only from the app's own mapping of exact spans.
            phrase = text.strip().strip('"').strip('*')
            matched = [k for k in ranking[:3] if phrase and phrase in SOURCES[k]]
            status = matched[0] if len(matched) == 1 and status == "stop" else "no unique quote"
        print(question, "=>", text.replace("\n", " ")[:260], status)


def similar_rows(opts):
    from retrieval_bge import encode
    # Near duplicates. Only the location, year, or type of fee may change.
    rows = [(site, year, kind) for site in range(100, 124) for year in range(2018, 2026)
            for kind in ["property tax", "water"]]
    passages = [f"Site {site} | {year} | {kind} statement | Amount billed $900 | "
                f"Payments ${i} | Balance due ${900-i}." for i, (site, year, kind) in enumerate(rows)]
    expected = [i for i in range(0, len(rows), 13)]
    queries = [f"What is the {rows[i][2]} balance for site {rows[i][0]} in {rows[i][1]}?" for i in expected]
    lexical = keywords(passages, list(range(len(rows))), queries)
    vectors = encode(opts.reader, opts.model, passages, queries)
    vectors /= np.linalg.norm(vectors, axis=1, keepdims=True)
    order = np.argsort(-(vectors[len(rows):] @ vectors[:len(rows)].T), axis=1, kind="stable")
    # These questions name a site and year explicitly. Apply both before narrowing the ranking.
    filtered, lexical_filtered, explicit_fields = [], [], []
    for q, ranking in zip(queries, order):
        loc = tuple(map(int, re.search(r"site (\d+) in (\d{4})", q).groups()))
        candidates = [i for i, row in enumerate(rows) if row[:2] == loc]
        filtered.append([i for i in ranking if i in candidates])
        lexical_filtered.extend(keywords([passages[i] for i in candidates], candidates, [q]))
        explicit_fields.append([i for i in candidates if rows[i][2] in q])
    print("Near duplicates", len(passages), "questions", len(expected))
    for name, results in [("BM25", lexical), ("BGE", order), ("BM25 + site/year", lexical_filtered),
                          ("BGE + site/year", filtered), ("site/year + exact fee name", explicit_fields)]:
        print(name, "hits@1,3,8", [sum(k in r[:n] for k, r in zip(expected, results)) for n in [1, 3, 8]])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--reader", type=Path, help="Local llama.cpp gguf-py directory")
    parser.add_argument("--model", type=Path, help="BGE small English v1.5 F16 file")
    parser.add_argument("--chat", type=Path, help="Optional existing MLX text model directory")
    parser.add_argument("--quote", action="store_true", help="Request an exact phrase and match it in the app")
    parser.add_argument("--similar", action="store_true", help="Stress test repeated table layouts")
    opts = parser.parse_args()
    if bool(opts.reader) != bool(opts.model) or ((opts.chat or opts.similar) and not opts.model):
        parser.error("Supply both --reader and --model for BGE, --chat or --similar.")
    lexical = keywords()
    report("BM25", lexical)
    report("BM25+filters", constrain(lexical))
    vectors = apple()
    if vectors is not None:
        semantic = dense(vectors)
        report("Apple", semantic)
        report("BM25+Apple", fuse(lexical, semantic))
        report("BM25+Apple+filters", constrain(fuse(lexical, semantic)))
    if opts.model and opts.reader:
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        from retrieval_bge import encode
        if opts.similar:
            similar_rows(opts)
        semantic = dense(encode(opts.reader, opts.model, TEXT, QUESTIONS))
        report("BGE", semantic)
        combined = fuse(lexical, semantic)
        report("BM25+BGE", combined)
        eligible = constrain(combined)
        report("BM25+BGE+filters", eligible)
        for q, keys in zip(QUESTIONS, eligible):
            print(q, keys[:3])
        if opts.chat:
            answers(eligible, opts.chat, opts.quote)


if __name__ == "__main__":
    main()
