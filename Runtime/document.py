"""Extract only document body text, never hyperlinks, external relationships or embedded media."""
import io
import sys
import zipfile
import xml.etree.ElementTree as ET


def extract(path):
    with zipfile.ZipFile(path) as doc:
        with doc.open("word/document.xml") as file:
            xml = file.read(8_000_001)
    if len(xml) > 8_000_000 or b"<!DOCTYPE" in xml.upper():
        raise ValueError
    out = []
    for _, node in ET.iterparse(io.BytesIO(xml), events=("end",)):
        tag = node.tag.split("}")[-1]
        if tag == "t":
            out.append(node.text or "")
        elif tag in ("p", "br", "cr"):
            out.append("\n")
        elif tag == "tab":
            out.append("\t")
    return "".join(out)


if __name__ == "__main__":
    try:
        print(extract(sys.argv[1]), end="")
    except Exception:
        sys.exit(1)
