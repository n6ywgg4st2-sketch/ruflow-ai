# Konkursų AI – macOS

Programa naudoja vietinę SwiftUI, SQLite ir Foundation architektūrą. Dokumentai
ir duomenų bazė saugomi `~/Library/Application Support/KonkursuAI/`; modelio
išvados skaičiuojamos lokaliai, be išorinių AI API.

## Vietinis AI ir OCR

Nustatymuose galima pasirinkti llama.cpp vykdomąjį failą ir importuoti GGUF
modelį į vietinę programos saugyklą. Vedlys pateikia oficialius Qwen3
Q4_K_M variantus:

| Modelis | Oficialus dydis | SHA-256 | Licencija |
|---|---:|---|---|
| Qwen3-4B Q4_K_M | 2 497 280 256 B | `7485fe6f11af29433bc51cab58009521f205840f5b4ae3a32fa7f92e8534fdf5` | Apache-2.0 |
| Qwen3-8B Q4_K_M | 5 027 783 488 B | `d98cdcbd03e17ce47681435b5150e34c1417f50b5c0019dd560e4882c5745785` | Apache-2.0 |

Modelio atsisiuntimas yra aiškus naudotojo veiksmas, o po jo tikrinamas failo
dydis ir SHA-256. Importuojant vietinį modelį tikrinama GGUF antraštė ir
rekomenduojama atminties riba. 16 GB įrenginyje 4B modelis yra taupesnis;
8B sunaudoja daugiau bendrosios atminties. Programos testas tikrina realią
lietuvišką ištrauką ir tikslią šaltinio citatą. Metal bandomas pirmiausia,
CPU paliekamas atsarginiam režimui.

Tesseract OCR komponento paruošimo scenarijus įtraukia vietinį vykdomąjį failą
ir `lit`, `eng`, `osd` duomenis. Kai komponento nėra, tekstinių dokumentų
analizė gali tęstis, o OCR / modelio būsena rodoma nustatymuose.

## Analizė ir dokumentų pildymas

„Analizuoti ir paruošti pasiūlymą“ apdoroja konkurso dokumentus, ištraukia
laukus, medžiagas ir reikalavimus, ieško tikslių kainyno kandidatų ir
perskaičiuoja sąmatą naudodamas `Decimal`. Kainos automatiškai nepatvirtinamos;
rankiniu būdu patvirtintos reikšmės išsaugomos.

„Kainynai“ priima CSV ir XLSX. XLSX importo metu naudotojas susieja pasirinktą
darbalapį ir stulpelius, įskaitant pasirenkamą ISO arba lietuviško formato
kainos galiojimo datą. Tiekėjų kontaktai saugomi atskiroje vietinėje SQLite
lentelėje. Medžiagų kainos paieška lygina tikslų pavadinimą, techninį aprašymą,
vienetą, valiutą ir galiojimą; pasirinkimą patvirtina naudotojas.

„Pildyti formą“ prieš eksportą parodo laukų ir reikšmių peržiūrą, po to sukuria
atskirą dokumento kopiją:

- DOCX: pakeičia `word/document.xml` esančius `{{lauko_raktas}}` žymeklius.
  Žymeklis turi būti viename Word teksto fragmente.
- XLSX: naudotojas nurodo jau esamus langelius ir darbalapio XML kelią.
  Formulių langeliai atmetami; nepaliesti lapai, stiliai ir ZIP įrašai
  išsaugomi.
- PDF: pildomi interaktyvūs teksto ir pasirinkimo (AcroForm) laukai.
  Neinteraktyvių PDF laukų pozicionavimas, piešimas ir vizualus dokumento
  atvaizdavimas prieš eksportą dar neįgyvendinti.

Programa niekada nekeičia pasirinkto originalo. Dokumento peržiūra šiame
leidime rodo laukų reikšmes ir susiejimus prieš išsaugojimą; tai nėra pilnas
vizualus DOCX/XLSX puslapių maketo tikrinimas.

## „GitHub Actions“ surinkimas

`.github/workflows/macos-build.yml` naudoja ARM64 `macos-26` runnerį, patikrina
Xcode/Swift, vykdo XCTest ir sukuria `.app`, DMG bei ZIP artefaktus.
`development` neįtraukia Qwen modelio ir leidžia tęsti, kai pasirenkami OCR
arba llama.cpp komponentai neprieinami; jų būsena rodoma programoje.

`full` variantas nebesustoja statiniu `exit 1`: jis parsisiunčia Qwen3-4B
Q4_K_M, patikrina SHA-256, reikalauja Tesseract `lit+eng+osd`, llama.cpp su
Metal, sintetinio OCR testo ir realaus vietinio modelio ištraukimo testo.
Modelis įtraukiamas į pilno varianto `.app`; Qwen3-8B galima importuoti
atskirai. Pilnas variantas generuojamas tik po sėkmingų parengties patikrų.

Artefaktų pavadinimai: `KonkursuAI-arm64-development.dmg/.zip` arba
`KonkursuAI-arm64-full.dmg/.zip`, taip pat `TestResults` ir `BuildLogs`.
`TestResults/Demo` papildomai pateikia sintetines užpildytas DOCX, XLSX ir PDF
kopijas bei jų tuščius šablonus.
Build nėra pasirašytas Developer ID sertifikatu ir nėra notarizuotas.

## Vietinis kūrimas ir testai

Su pilnu Xcode:

```bash
macos/KonkursuAI/scripts/test.sh
macos/KonkursuAI/scripts/package-dmg.sh
```

Komandinės eilutės įrankių aplinkoje programa gali susikompiliuoti su macOS
SDK, tačiau XCTest bibliotekai reikia pilno Xcode:

```bash
cd macos/KonkursuAI
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk swift build -c release
```

Vietinis `.app` pasirašomas laikinu `ad hoc` parašu. Gamybiniam platinimui
reikia Developer ID pasirašymo, notarizavimo ir jų patikros.
