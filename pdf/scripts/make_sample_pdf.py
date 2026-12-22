#!/usr/bin/env python3
"""Generate a small, valid, multi-page PDF with real selectable text for testing."""

from pathlib import Path
import sys


def make_pdf(out_path: Path) -> None:
    objects: list[bytes] = []

    def add_obj(body: bytes) -> int:
        objects.append(body)
        return len(objects)

    # 1: Catalog (placeholder kids updated below)
    add_obj(b"<< /Type /Catalog /Pages 2 0 R >>")
    # 2: Pages (placeholder updated below)
    add_obj(b"")
    # 3: Font (Helvetica, standard Type1)
    font_id = add_obj(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    # 4: Bold Font
    bold_id = add_obj(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold >>")

    page_ids = []
    pages = [
        [
            ("F2", 22, 72, 730, "md-pdf Sample Document"),
            ("F1", 12, 72, 690, "This is a clean test PDF for verifying annotation editing and in-place save."),
            ("F1", 12, 72, 668, "Try highlighting this sentence with the pdf.js highlight tool."),
            ("F1", 12, 72, 646, "Add a free-text note, draw an ink stroke, or place a signature anywhere."),
            ("F1", 12, 72, 624, "Press Ctrl+S to atomically write annotations straight back to this file."),
            ("F1", 11, 72, 580, "Section 1: Overview"),
            ("F1", 11, 72, 560, "Aerogel serves the viewer over localhost and provides native open_file,"),
            ("F1", 11, 72, 544, "save_file (atomic temp+fsync+rename), and stat_file conflict detection."),
        ],
        [
            ("F2", 18, 72, 730, "Page 2: Verification Notes"),
            ("F1", 12, 72, 690, "Multi-page navigation, thumbnails, zoom, and search should all work."),
            ("F1", 12, 72, 668, "Annotations saved on page 1 or page 2 persist in the PDF /Annots array."),
        ],
    ]

    for lines in pages:
        cmds = ["BT"]
        for font, size, x, y, text in lines:
            esc = text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")
            cmds.append(f"/{font} {size} Tf")
            cmds.append(f"1 0 0 1 {x} {y} Tm")
            cmds.append(f"({esc}) Tj")
        cmds.append("ET")
        stream = ("\n".join(cmds) + "\n").encode("latin-1")
        content_id = add_obj(
            f"<< /Length {len(stream)} >>\nstream\n".encode("ascii")
            + stream
            + b"endstream"
        )
        page_id = add_obj(
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
            f"/Resources << /Font << /F1 {font_id} 0 R /F2 {bold_id} 0 R >> >> "
            f"/Contents {content_id} 0 R >>".encode("ascii")
        )
        page_ids.append(page_id)

    kids = " ".join(f"{pid} 0 R" for pid in page_ids).encode("ascii")
    objects[1] = f"<< /Type /Pages /Kids [ {kids.decode()} ] /Count {len(page_ids)} >>".encode("ascii")

    buf = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = [0]
    for idx, body in enumerate(objects, start=1):
        offsets.append(len(buf))
        buf.extend(f"{idx} 0 obj\n".encode("ascii"))
        buf.extend(body)
        buf.extend(b"\nendobj\n")

    xref_pos = len(buf)
    buf.extend(f"xref\n0 {len(objects) + 1}\n".encode("ascii"))
    buf.extend(b"0000000000 65535 f \n")
    for off in offsets[1:]:
        buf.extend(f"{off:010d} 00000 n \n".encode("ascii"))

    buf.extend(
        f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\n"
        f"startxref\n{xref_pos}\n%%EOF\n".encode("ascii")
    )

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(buf)
    print(f"Wrote {out_path} ({len(buf)} bytes, {len(page_ids)} pages)")


if __name__ == "__main__":
    dest = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("testdata/sample.pdf")
    make_pdf(dest)
