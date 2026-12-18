#!/usr/bin/env python3
"""Create and independently inspect DOCX/XLSX fixtures (openpyxl, python-docx)."""
import sys
import stat
from datetime import datetime
from decimal import Decimal
from pathlib import Path
from zipfile import ZipFile, ZipInfo
from xml.etree import ElementTree

from docx import Document
from docx.oxml import OxmlElement
from docx.oxml.ns import qn
from openpyxl import Workbook, load_workbook
from openpyxl.utils.datetime import MAC_EPOCH
from openpyxl.worksheet.formula import ArrayFormula


root = Path(sys.argv[2])
root.mkdir(parents=True, exist_ok=True)

if sys.argv[1] == "create":
    book = Workbook()
    sheet = book.active
    sheet.title = "Žiniaraštis"
    sheet.append(["Pozicija", "Medžiaga", "Aprašymas", "Vnt.", "Kiekis", "Pastabos", "Vieneto kaina", "Suma"])
    for i in range(1, 51):
        sheet.append([i, f"Medžiaga {i:02}", f"Specifikacija {i:02}", "vnt.", i, "", None, f"=E{i+1}*G{i+1}"])
        sheet[f"G{i+1}"].number_format = '#,##0.00 "€"'
    checks = book.create_sheet("Tipai")
    checks["D12"] = None
    checks["D12"].number_format = "0.00"
    checks["D13"] = 5
    checks["D13"].number_format = "0"
    checks["D14"] = 0
    checks["D14"].number_format = "0.00%"
    checks["D15"] = 0
    checks["D15"].number_format = "yyyy-mm-dd"
    checks["D16"] = "Pradinis"
    checks["D17"] = "=B12*C12"
    checks["D18"] = ArrayFormula("D18:D19", "=B12:C12")
    checks["D19"].number_format = "0.00"
    book.save(root / "Kiekiu_ziniarastis.xlsx")

    change_book = Workbook()
    change_sheet = change_book.active
    change_sheet.title = "Žiniaraštis"
    change_sheet.append(["Pozicija", "Medžiaga", "Aprašymas", "Vnt.", "Kiekis", "Pastabos", "Vieneto kaina", "Suma"])
    change_sheet.append([1, "mineralinė vata", "lambda 0,035", "m2", 150, "", None, "=E2*G2"])
    change_sheet["G2"].number_format = "0.00"
    change_book.save(root / "Kiekio_pokycio_ziniarastis.xlsx")

    book.epoch = MAC_EPOCH
    book.save(root / "1904.xlsx")
    for name, cell in (
        ("tuscias", '<c r="D12"/>'),
        ("skaicius", '<c r="D12" s="1"><v>5</v></c>'),
        ("formule", '<c r="D12"><f>B12*C12</f></c>'),
    ):
        with ZipFile(root / "Kiekiu_ziniarastis.xlsx") as source, ZipFile(root / f"D12_{name}.xlsx", "w") as target:
            for entry in source.infolist():
                data = source.read(entry.filename)
                if entry.filename == "xl/worksheets/sheet2.xml":
                    text = data.decode()
                    start = text.index('<c r="D12"')
                    end = text.index("</c>", start) + len("</c>")
                    data = (text[:start] + cell + text[end:]).encode()
                target.writestr(entry, data)
    with ZipFile(root / "Kiekiu_ziniarastis.xlsx") as source, ZipFile(root / "vardu_sritis.xlsx", "w") as target:
        for entry in source.infolist():
            data = source.read(entry.filename)
            if entry.filename == "xl/worksheets/sheet2.xml":
                data = ElementTree.tostring(ElementTree.fromstring(data), encoding="utf-8", xml_declaration=True)
            target.writestr(entry, data)

    with ZipFile(root / "Kiekiu_ziniarastis.xlsx") as source, ZipFile(root / "nesaugus_rysys.xlsx", "w") as target:
        for entry in source.infolist():
            data = source.read(entry.filename)
            if entry.filename == "xl/_rels/workbook.xml.rels":
                relationships = ElementTree.fromstring(data)
                for rel in relationships:
                    if rel.attrib.get("Target", "").endswith("/sheet1.xml"):
                        rel.set("Target", "../workbook.xml")
                data = ElementTree.tostring(relationships, encoding="utf-8", xml_declaration=True)
            target.writestr(entry, data)

    with ZipFile(root / "Kiekiu_ziniarastis.xlsx") as source, ZipFile(root / "simboline_nuoroda.xlsx", "w") as target:
        for entry in source.infolist():
            if entry.filename == "xl/worksheets/sheet1.xml":
                link = ZipInfo(entry.filename)
                link.create_system = 3
                link.external_attr = (stat.S_IFLNK | 0o777) << 16
                target.writestr(link, "sheet2.xml")
            else:
                target.writestr(entry, source.read(entry.filename))

    with ZipFile(root / "Kiekiu_ziniarastis.xlsx") as source, ZipFile(root / "darbalapiu_rysiai.xlsx", "w") as target:
        for entry in source.infolist():
            data = source.read(entry.filename)
            if entry.filename == "xl/_rels/workbook.xml.rels":
                relationships = ElementTree.fromstring(data)
                for rel in relationships:
                    if rel.attrib.get("Target", "").endswith("/sheet1.xml"):
                        rel.set("Target", "worksheets/straipsnis.xml")
                data = ElementTree.tostring(relationships, encoding="utf-8", xml_declaration=True)
            elif entry.filename == "[Content_Types].xml":
                types = ElementTree.fromstring(data)
                for item in types:
                    if item.attrib.get("PartName") == "/xl/worksheets/sheet1.xml":
                        item.set("PartName", "/xl/worksheets/straipsnis.xml")
                data = ElementTree.tostring(types, encoding="utf-8", xml_declaration=True)
            elif entry.filename == "xl/worksheets/sheet1.xml":
                sheet_xml = ElementTree.fromstring(data)
                labels = {
                    "A1": "Eil. Nr.", "B1": "Medžiagos arba darbo pavadinimas",
                    "C1": "Techniniai duomenys", "D1": "Mato vienetas",
                    "E1": "Projektinis kiekis", "G1": "Vieneto kaina, Eur be PVM",
                    "H1": "Bendra suma, Eur be PVM",
                }
                for cell in sheet_xml.iter("{http://schemas.openxmlformats.org/spreadsheetml/2006/main}c"):
                    if cell.attrib.get("r") in labels:
                        cell.find(".//{http://schemas.openxmlformats.org/spreadsheetml/2006/main}t").text = labels[cell.attrib["r"]]
                data = ElementTree.tostring(sheet_xml, encoding="utf-8", xml_declaration=True)
                target.writestr("xl/worksheets/straipsnis.xml", data)
                target.writestr("xl/worksheets/sheet99.xml", data)
                continue
            target.writestr(entry, data)

    price_book = Workbook()
    prices = price_book.active
    prices.append(["Kodas", "Pavadinimas", "Aprašymas", "Vnt.", "Kaina"])
    for i in range(1, 46):
        prices.append([f"P{i:02}", f"Medžiaga {i:02}", f"Specifikacija {i:02}", "vnt.", i + .5])
    price_book.save(root / "Tiekejo_kainynas.xlsx")
    faulty = Workbook()
    faulty_sheet = faulty.active
    faulty_sheet.title = "Kainos"
    faulty_sheet.append(["Pavadinimas", "Vienetas", "Kaina"])
    faulty_sheet.append(["Vata", "m2", 10])
    faulty_sheet.append(["Formulė", "m2", "=1+1"])
    faulty_sheet.append(["Tuščia", "m2", None])
    faulty_sheet.append(["Netinkama", "m2", "nežinoma"])
    faulty_sheet.append(["Tarpinė suma", None, 30])
    faulty_sheet.append(["Kabelis", "m", 2])
    faulty_sheet.append(["Loginė reikšmė", "m", True])
    faulty.save(root / "Kainyno_klaidos.xlsx")
    with ZipFile(root / "Tiekejo_kainynas.xlsx") as source, ZipFile(root / "Nestandartinis_kainynas.xlsx", "w") as target:
        for entry in source.infolist():
            data = source.read(entry.filename)
            if entry.filename == "xl/_rels/workbook.xml.rels":
                relationships = ElementTree.fromstring(data)
                for rel in relationships:
                    if rel.attrib.get("Target", "").endswith("/sheet1.xml"):
                        rel.set("Target", "worksheets/kainos.xml")
                data = ElementTree.tostring(relationships, encoding="utf-8", xml_declaration=True)
            elif entry.filename == "[Content_Types].xml":
                types = ElementTree.fromstring(data)
                for item in types:
                    if item.attrib.get("PartName") == "/xl/worksheets/sheet1.xml":
                        item.set("PartName", "/xl/worksheets/kainos.xml")
                data = ElementTree.tostring(types, encoding="utf-8", xml_declaration=True)
            elif entry.filename == "xl/worksheets/sheet1.xml":
                target.writestr("xl/worksheets/kainos.xml", data)
                continue
            target.writestr(entry, data)

    spec = Document()
    spec.add_heading("Techninė specifikacija", 0)
    spec.add_paragraph("Sintetinės pozicijos nurodytos kiekių žiniaraštyje.")
    for i in range(1, 51):
        spec.add_paragraph(f"{i}. Medžiaga {i:02} — Specifikacija {i:02}; kiekis {i} vnt.")
    spec.save(root / "Technine_specifikacija.docx")

    proposal = Document()
    proposal.add_heading("Pasiūlymo forma", 0)
    paragraph = proposal.add_paragraph("Įmonė: ")
    paragraph.add_run("{{company_").bold = True
    paragraph.add_run("name}}")
    table = proposal.add_table(rows=1, cols=2)
    table.cell(0, 0).text = "Pasiūlymo suma"
    table.cell(0, 1).text = "{{offer_total}}"
    proposal.save(root / "Pasiulymo_forma.docx")
    plain = Document()
    plain.add_heading("Pasiūlymo forma be žymeklių", 0)
    table = plain.add_table(rows=4, cols=2)
    table.cell(0, 0).text = "Įmonės pavadinimas"
    table.cell(1, 0).text = "Įmonės kodas"
    table.cell(2, 0).text = "Deklaracija"
    table.cell(3, 0).text = "Įmonės kodas"
    table.cell(3, 1).text = "Anksčiau įrašyta"
    def content_control(label, value, *, placeholder=False, locked=False, bound=False):
        control = OxmlElement("w:sdt")
        props = OxmlElement("w:sdtPr")
        alias = OxmlElement("w:alias")
        alias.set(qn("w:val"), label)
        props.append(alias)
        props.append(OxmlElement("w:text"))
        if placeholder:
            props.append(OxmlElement("w:showingPlcHdr"))
        if locked:
            props.append(OxmlElement("w:lock"))
        if bound:
            props.append(OxmlElement("w:dataBinding"))
        content = OxmlElement("w:sdtContent")
        paragraph, run, text = (OxmlElement(name) for name in ("w:p", "w:r", "w:t"))
        text.text = value
        run.append(text)
        paragraph.append(run)
        content.append(paragraph)
        control.append(props)
        control.append(content)
        plain.element.body.insert(len(plain.element.body) - 1, control)

    content_control("Įmonės pavadinimas", "Įrašykite pavadinimą", placeholder=True)
    content_control("Įmonės kodas", "")
    content_control("Įmonės kodas", "123 senas")
    content_control("Įmonės kodas", "{{company_name}}", placeholder=True, locked=True)
    content_control("Įmonės kodas", "Susietas", placeholder=True, bound=True)
    content_control("Deklaracija", "Nepatvirtinta", placeholder=True)
    underlined = plain.add_paragraph("Įmonės kodas: ")
    underlined.add_run("__").underline = True
    underlined.add_run("___").underline = True
    plain.add_paragraph("Deklaracija: ______")
    plain.add_paragraph("Įmonės kodas: 123___")
    plain.save(root / "Pasiulymo_forma_be_zymekliu.docx")
elif sys.argv[1] == "verify":
    custom = load_workbook(root / "darbalapiu_rysiai_uzpildytas.xlsx")
    assert custom.sheetnames == ["Žiniaraštis", "Tipai"]
    assert custom["Žiniaraštis"]["G2"].value == 13.75
    assert custom["Žiniaraštis"]["H2"].value == "=E2*G2"
    assert load_workbook(root / "darbalapiu_rysiai.xlsx")["Žiniaraštis"]["G2"].value is None
    original = load_workbook(root / "Kiekiu_ziniarastis.xlsx")
    filled = load_workbook(root / "Kiekiu_ziniarastis_uzpildytas.xlsx")
    assert filled.sheetnames == original.sheetnames
    s = filled["Žiniaraštis"]
    assert s.max_row == 51
    for i in range(1, 51):
        cell = s[f"G{i+1}"]
        assert cell.value == (i + .5 if i <= 45 else None), (i, cell.value)
        assert cell.number_format == original["Žiniaraštis"][f"G{i+1}"].number_format
        assert s[f"H{i+1}"].value == f"=E{i+1}*G{i+1}"
        assert original["Žiniaraštis"][f"G{i+1}"].value is None
    t = filled["Tipai"]
    assert t["D12"].value == 12.5 and t["D12"].data_type == "n"
    assert t["D13"].value == 7 and t["D13"].number_format == "0"
    assert t["D14"].value == .21 and t["D14"].number_format == "0.00%"
    assert t["D15"].value == datetime(2026, 12, 17) and t["D15"].number_format == "yyyy-mm-dd"
    assert t["D16"].value == "Ąžuolas & Co"
    assert t["D17"].value == "=B12*C12"
    assert load_workbook(root / "1904_uzpildytas.xlsx")["Tipai"]["D15"].value == datetime(2026, 12, 17)
    assert load_workbook(root / "vardu_sritis_uzpildytas.xlsx")["Tipai"]["D12"].value == 12.5
    for name in ("tuscias", "skaicius"):
        assert load_workbook(root / f"D12_{name}_uzpildytas.xlsx")["Tipai"]["D12"].value == 12.5
    assert not (root / "D12_formule_uzpildytas.xlsx").exists()
    assert filled.calculation.fullCalcOnLoad and filled.calculation.forceFullCalc
    word = Document(root / "Pasiulymo_forma_uzpildyta.docx")
    assert "UAB Ąžuolas & partneriai" in "\n".join(p.text for p in word.paragraphs)
    assert word.tables[0].cell(0, 1).text == "JUODRAŠTIS – suma nenurodyta, trūksta 5 kainų"
    sale = load_workbook(root / "Pardavimo_kainos_50.xlsx")["Žiniaraštis"]
    sale_total = sum(Decimal(str(sale[f"E{row}"].value)) * Decimal(str(sale[f"G{row}"].value))
                     for row in range(2, 52))
    assert sale_total == Decimal("67095.00")
    assert Document(root / "Pardavimo_kainos_50.docx").tables[0].cell(0, 1).text == "67095 EUR be PVM"
    change = load_workbook(root / "Kiekio_pokycio_juodrastis.xlsx")
    assert change["Žiniaraštis"]["E2"].value == 150
    assert change["Žiniaraštis"]["G2"].value == 12
    assert change["Žiniaraštis"]["H2"].value == "=E2*G2"
    assert change["Žiniaraštis"]["G2"].number_format == "0.00"
    assert change.calculation.fullCalcOnLoad and change.calculation.forceFullCalc
    assert load_workbook(root / "Kiekio_pokycio_ziniarastis.xlsx")["Žiniaraštis"]["G2"].value is None
    assert Document(root / "Kiekio_pokycio_juodrastis.docx").tables[0].cell(0, 1).text == "1800 EUR be PVM"
    assert "{{company_name}}" in "\n".join(p.text for p in Document(root / "Pasiulymo_forma.docx").paragraphs)
    filled_plain = Document(root / "Pasiulymo_forma_be_zymekliu_uzpildyta.docx")
    assert filled_plain.tables[0].cell(0, 1).text == "UAB Ąžuolas & partneriai"
    assert filled_plain.tables[0].cell(1, 1).text == "123456789"
    assert filled_plain.tables[0].cell(2, 1).text == ""
    assert filled_plain.tables[0].cell(3, 1).text == "Anksčiau įrašyta"
    assert Document(root / "Pasiulymo_forma_be_zymekliu.docx").tables[0].cell(0, 1).text == ""
    assert "Įmonės kodas: 123456789" in [p.text for p in filled_plain.paragraphs]
    assert "Deklaracija: ______" in [p.text for p in filled_plain.paragraphs]
    assert "Įmonės kodas: 123___" in [p.text for p in filled_plain.paragraphs]
    assert "Įmonės kodas: _____" in [p.text for p in Document(root / "Pasiulymo_forma_be_zymekliu.docx").paragraphs]
    assert any(p.text == "Įmonės kodas: 123456789" and p.runs[1].underline for p in filled_plain.paragraphs)
    ns = {"w": "http://schemas.openxmlformats.org/wordprocessingml/2006/main"}
    with ZipFile(root / "Pasiulymo_forma_be_zymekliu_uzpildyta.docx") as archive:
        xml = ElementTree.fromstring(archive.read("word/document.xml"))
        controls = xml.findall(".//w:sdt", ns)
        values = ["".join(node.text or "" for node in control.findall(".//w:sdtContent//w:t", ns)) for control in controls]
        assert values == ["UAB Ąžuolas & partneriai", "123456789", "123 senas", "{{company_name}}", "Susietas", "Nepatvirtinta"], values
        assert controls[0].find(".//w:showingPlcHdr", ns) is None
        assert controls[3].find(".//w:showingPlcHdr", ns) is not None
    total = sum(i * (i + .5) for i in range(1, 46))
    print(f"GERAI: iš naujo atidaryti XLSX ir DOCX; 45 kainos, 5 tušti langeliai, žinoma suma {total:.2f} EUR")
else:
    raise SystemExit("Naudokite create arba verify")
