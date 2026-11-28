"""Bounded local spreadsheet decoder. No formulas, links, macros or embedded objects run."""
import csv
import decimal
import struct
import subprocess
import tempfile
import json
import posixpath
import re
import sys
import zipfile
from pathlib import Path
from xml.etree import ElementTree as ET

MAX_ROWS, MAX_COLS, MAX_SHEETS = 1100, 100, 16
MAX_PART, MAX_TOTAL = 10 * 1024**2, 24 * 1024**2


class Invalid(ValueError):
    pass


def bounded(value, maximum, reason):
    if value > maximum:
        raise Invalid(reason)


def local(tag):
    return tag.rsplit("}", 1)[-1]


def retail_currency_format(fid, fmt):
    # These styles can supply a monetary number only to a labelled PVP column.
    # A bare $ and the workbook locale do not establish a particular currency.
    if fid in (5, 6, 7, 8, 41, 42, 43, 44):
        return "$"
    symbol = r'(?:\[\$(MXN|USD|EUR|\$)(?:-[0-9A-Fa-f]+)?\]|"(MXN|USD|EUR|\$)"|(MXN|USD|EUR|\$))'
    number = r'(?:0|#,##0)(?:\.0{1,2})?'
    for pattern in (symbol + r'\s*' + number, number + r'\s*' + symbol):
        match = re.fullmatch(pattern, fmt, re.IGNORECASE)
        if match:
            return next(v for v in match.groups() if v).upper()
    return None


def integer_text(value):
    if len(value) > 32:
        return value
    try:
        number = decimal.Decimal(value)
        if number.is_finite() and number == number.to_integral_value() and abs(number) < 10**16:
            return str(int(number))
    except decimal.InvalidOperation:
        pass
    return value


class Workbook:
    def __init__(self):
        self.sheets = []
        self.count = 0

    def sheet(self, name, hidden=False):
        bounded(len(self.sheets) + 1, MAX_SHEETS, "El archivo supera 16 hojas.")
        rows = []
        self.sheets.append({"name": name[:120], "rows": rows, "hidden": hidden})
        return rows

    def row(self, sheet, number, cells):
        if cells:
            self.count += 1
            bounded(self.count, MAX_ROWS, "El archivo tiene demasiadas filas. Divídalo en documentos más pequeños.")
            sheet.append([number, cells])

    def xlsx(self, path):
        with zipfile.ZipFile(path) as archive:
            entries = archive.infolist()
            bounded(len(entries), 1200, "Libro Excel demasiado complejo.")
            bounded(sum(e.file_size for e in entries), MAX_TOTAL, "El contenido descomprimido del libro es demasiado grande.")
            names = [e.filename for e in entries]
            if len(set(names)) != len(names) or any(e.flag_bits & 1 for e in entries):
                raise Invalid("El libro está cifrado o tiene componentes repetidos.")

            def xml(name):
                bounded(archive.getinfo(name).file_size, MAX_PART, "Una hoja o componente es demasiado grande.")
                source = archive.read(name).decode("utf-8-sig")
                if re.search(r"<!\s*(?:DOCTYPE|ENTITY)", source, re.I):
                    raise Invalid("El libro contiene declaraciones XML no admitidas.")
                return ET.fromstring(source)

            book = xml("xl/workbook.xml")
            links = {rel.get("Id"): rel for rel in xml("xl/_rels/workbook.xml.rels")}
            strings = []
            if "xl/sharedStrings.xml" in names:
                strings = ["".join(n.text or "" for n in si.iter() if local(n.tag) == "t") for si in xml("xl/sharedStrings.xml")]
            formats, styles = {}, [0]
            if "xl/styles.xml" in names:
                style = xml("xl/styles.xml")
                for node in style:
                    if local(node.tag) == "numFmts":
                        formats = {int(f.get("numFmtId")): f.get("formatCode", "") for f in node}
                    if local(node.tag) == "cellXfs":
                        styles = [int(f.get("numFmtId", "0")) for f in node]
            for info in book.iter():
                if local(info.tag) != "sheet":
                    continue
                rid = next((v for k, v in info.attrib.items() if local(k) == "id"), None)
                rel = links[rid]
                if rel.get("TargetMode") == "External" or not rel.get("Type", "").endswith("/worksheet"):
                    raise Invalid("Solo se admiten hojas de datos locales en este libro.")
                target = rel.get("Target", "")
                name = posixpath.normpath(target.lstrip("/") if target.startswith("/") else posixpath.join("xl", target))
                if not name.startswith("xl/worksheets/"):
                    raise Invalid("La referencia de una hoja no es válida.")
                sheet = self.sheet(info.get("name", "Hoja"), info.get("state", "visible") != "visible")
                document = xml(name)
                merged = {n.get("ref", "").split(":")[0] for n in document.iter() if local(n.tag) == "mergeCell" and ":" in n.get("ref", "")}
                hidden_columns = [(int(n.get("min")), int(n.get("max"))) for n in document.iter() if local(n.tag) == "col" and n.get("hidden") in ("1", "true")]
                for n, row in enumerate((n for n in document.iter() if local(n.tag) == "row"), 1):
                    number = int(row.get("r", str(n)))
                    cells = []
                    last = -1
                    for c in row:
                        if local(c.tag) != "c":
                            continue
                        ref = c.get("r", "")
                        if ref:
                            address = re.fullmatch(r"([A-Z]{1,3})([1-9]\d{0,6})", ref)
                            if not address or int(address[2]) != number:
                                raise Invalid("Una celda tiene una referencia de fila inválida.")
                            col = 0
                            for letter in address[1]:
                                col = 26 * col + ord(letter) - 64
                            col -= 1
                        else:
                            col = last + 1
                        if col <= last:
                            raise Invalid("El libro repite una columna de la misma fila.")
                        last = col
                        monetary = None
                        t = c.get("t", "n")
                        raw = next((x.text or "" for x in c if local(x.tag) == "v"), "")
                        unsafe = ref in merged or row.get("hidden") in ("1", "true") or any(lo <= col + 1 <= hi for lo,hi in hidden_columns) or any(local(x.tag) == "f" for x in c)
                        if t == "inlineStr":
                            raw = "".join(x.text or "" for x in c.iter() if local(x.tag) == "t")
                        elif t == "s":
                            index = int(raw)
                            if not 0 <= index < len(strings):
                                raise Invalid("Referencia de texto Excel inválida.")
                            raw = strings[index]
                        elif t == "n" and raw:
                            index = int(c.get("s", "0"))
                            if not 0 <= index < len(styles):
                                raise Invalid("Formato de celda no válido.")
                            fid = styles[index]
                            fmt = formats.get(fid, "")
                            if not unsafe:
                                monetary = retail_currency_format(fid, fmt)
                            unsafe = unsafe or not (fid in (0, 1, 2, 3, 4) or re.fullmatch(r"(?:0{1,24}|#,##0)(?:\.0{1,3})?", fmt))
                            raw = integer_text(raw)
                            if re.fullmatch(r"0{2,24}", fmt) and raw.isdigit():
                                raw = raw.zfill(len(fmt))
                        elif t != "str":
                            unsafe = True
                        if raw.strip() or unsafe:
                            bounded(col + 1, MAX_COLS, "Una hoja supera 100 columnas con datos.")
                            bounded(len(raw), 4096, "Una celda contiene demasiado texto.")
                            cells.append([col, raw.strip(), bool(unsafe)] + ([monetary] if monetary else []))
                    self.row(sheet, number, cells)

    def xls(self, path):
        if sys.platform == "darwin":
            library = Path.home() / "Library/Application Support/Anaquel/runtime-importacion/xlrd"
            if library.is_dir():
                sys.path.insert(0, str(library))
        try:
            import xlrd
        except ImportError:
            raise Invalid("Este equipo requiere convertir el archivo .xls a .xlsx desde Excel o LibreOffice.")
        book = xlrd.open_workbook(path, on_demand=True, formatting_info=True, ragged_rows=True)
        try:
            bounded(book.nsheets, MAX_SHEETS, "El archivo supera 16 hojas.")
            for i in range(book.nsheets):
                sheet = book.sheet_by_index(i)
                rows = self.sheet(sheet.name, bool(sheet.visibility))
                bounded(sheet.nrows, 5000, "La hoja .xls es demasiado extensa.")
                bounded(sheet.ncols, MAX_COLS, "Una hoja supera 100 columnas.")
                # xlrd exposes cached formula results as ordinary cells. Mark their BIFF addresses.
                formulas = set()
                pos = book._sh_abs_posn[i]
                depth = 0
                while True:
                    opcode, size = struct.unpack_from("<HH", book.mem, pos)
                    pos += 4
                    if pos + size > len(book.mem):
                        raise Invalid("Registro de hoja .xls incompleto.")
                    if opcode in (0x0809, 0x0409, 0x0209, 0x0009):
                        depth += 1
                    elif opcode == 0x000A:
                        depth -= 1
                        if depth == 0:
                            break
                    elif depth == 1 and opcode in (0x0006, 0x0206, 0x0406):
                        formulas.add(struct.unpack_from("<HH", book.mem, pos))
                    pos += size
                merged = {(r, c) for r, _, c, _ in sheet.merged_cells}
                for r in range(sheet.nrows):
                    cells = []
                    for col, cell in enumerate(sheet.row(r)):
                        if cell.ctype in (xlrd.XL_CELL_EMPTY, xlrd.XL_CELL_BLANK):
                            continue
                        unsafe = cell.ctype not in (xlrd.XL_CELL_TEXT, xlrd.XL_CELL_NUMBER) or (r, col) in merged or (r, col) in formulas or bool(getattr(sheet.rowinfo_map.get(r), "hidden", False)) or bool(getattr(sheet.colinfo_map.get(col), "hidden", False))
                        monetary = None
                        raw = str(cell.value).strip()
                        if cell.ctype == xlrd.XL_CELL_NUMBER:
                            fid = book.xf_list[cell.xf_index].format_key
                            fmt = book.format_map[fid].format_str
                            if not unsafe:
                                monetary = retail_currency_format(fid, fmt)
                            unsafe = unsafe or not re.fullmatch(r"(?:General|(?:0{1,24}|#,##0)(?:\.0{1,3})?)", fmt, re.I)
                            raw = integer_text(raw)
                            if fmt.startswith("00") and raw.isdigit():
                                raw = raw.zfill(len(fmt))
                        bounded(len(raw), 4096, "Una celda contiene demasiado texto.")
                        cells.append([col, raw, bool(unsafe)] + ([monetary] if monetary else []))
                    self.row(rows, r + 1, cells)
                book.unload_sheet(i)
        finally:
            book.release_resources()


def pdf(path):
    def execute(args, timeout):
        completed = subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL, timeout=timeout)
        return completed.returncode == 0

    pages, ocr_pages = [], 0
    with tempfile.TemporaryDirectory() as out:
        root = Path(out)
        bbox = root / "text.xml"
        if not execute(["pdftotext", "-enc", "UTF-8", "-bbox", "-f", "1", "-l", "26", path, str(bbox)], 10):
            raise Invalid("No se pudo leer el PDF. Revise si está dañado o protegido.")
        bounded(bbox.stat().st_size, MAX_PART, "El PDF tiene demasiado texto.")
        for i, page in enumerate((n for n in ET.parse(bbox).iter() if local(n.tag) == "page"), 1):
            bounded(i, 25, "El PDF supera 25 páginas.")
            words = []
            for word in page.iter():
                if local(word.tag) == "word":
                    x, y, x2, y2 = [float(word.get(k)) for k in ["xMin", "yMin", "xMax", "yMax"]]
                    words.append([x, y, x2-x, y2-y, word.text or "", False])
            bounded(len(words), 6000, "Una página de PDF tiene demasiado texto.")
            if len(words) >= 4 and any(re.search(r"\d", w[4]) for w in words):
                pages.append({"words": words, "mode": "text"})
                continue
            if ocr_pages >= 4:
                pages.append({"words": words, "mode": "unread", "reason": "Página sin texto suficiente. Divida el PDF para reconocer un máximo de cuatro páginas escaneadas por archivo."})
                continue
            ocr_pages += 1
            try:
                raster = str(root / ("scan" + str(i)))
                ok = execute(["pdftoppm", "-f", str(i), "-l", str(i), "-scale-to", "1800", "-singlefile", "-png", path, raster], 6)
                ok = ok and execute(["tesseract", raster+".png", raster, "-l", "spa+eng", "--psm", "6", "tsv"], 10)
                found = []
                if ok:
                    with open(raster+".tsv", encoding="utf-8") as stream:
                        for r in csv.DictReader(stream, delimiter="\t", quoting=csv.QUOTE_NONE):
                            if r["level"] == "5" and (r["text"] or "").strip():
                                found.append([*[int(r[k]) for k in ("left","top","width","height")], r["text"], float(r["conf"]) < 80])
                    bounded(len(found), 6000, "Una página de PDF tiene demasiado texto.")
                pages.append({"words": found or words, "mode": "ocr" if found else "unread"})
            except (OSError, subprocess.TimeoutExpired):
                pages.append({"words": words, "mode": "unread"})
    return pages


if __name__ == "__main__":
    try:
        result = Workbook()
        if sys.argv[1] == "pdf":
            print(json.dumps(pdf(sys.argv[2]), ensure_ascii=False))
            sys.exit(0)
        if sys.argv[1] == "xlsx":
            result.xlsx(sys.argv[2])
        else:
            result.xls(sys.argv[2])
        print(json.dumps(result.sheets, ensure_ascii=False))
    except Invalid as e:
        print(str(e), file=sys.stderr)
        sys.exit(2)
    except Exception:
        print("No se pudo leer el libro. Guárdelo sin contraseña en formato .xlsx.", file=sys.stderr)
        sys.exit(2)
