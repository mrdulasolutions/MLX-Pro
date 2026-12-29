"""Offline checks for source checkouts, including files copied into the app."""
import ast
import json
from pathlib import Path
import re
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parents[1]
errors = []


def check_doc(path):
    text = path.read_text(encoding="utf-8")
    links = re.findall(r"\[[^\]]*\]\(([^)]+)\)", text)
    links += re.findall(r'(?:href|src|srcset)="([^"]+)"', text)
    for link in links:
        if link.startswith(("https://", "http://", "#", "mailto:")):
            continue
        target = (path.parent / unquote(link.split("#")[0])).resolve()
        if not target.is_relative_to(ROOT) or not target.exists():
            errors.append(f"{path.relative_to(ROOT)} has a broken link to {link}")


for doc in [*ROOT.glob("*.md"), *(ROOT / "Docs").rglob("*.md")]:
    check_doc(doc)

for folder in ["Runtime", "Tests", "Scripts"]:
    for path in (ROOT / folder).glob("*.py"):
        ast.parse(path.read_bytes(), filename=str(path.relative_to(ROOT)))

for path in (ROOT / "Runtime").glob("*.json"):
    json.loads(path.read_text(encoding="utf-8"))

for path in (ROOT / "Runtime").rglob("*"):
    if path.is_symlink() or path.suffix.lower() in {
        ".pem", ".key", ".sqlite", ".p12", ".gguf", ".safetensors", ".pdf", ".zip", ".log",
    }:
        errors.append(f"Unexpected bundled file {path.relative_to(ROOT)}")

if errors:
    raise SystemExit("\n".join(errors))
print("PASS local documentation links, Python syntax and runtime resources")
