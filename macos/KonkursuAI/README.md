# Konkursų AI – macOS bandomoji versija

Programa veikia vietoje ir saugo SQLite bei dokumentų kopijas naudotojo
kompiuteryje. Tai dar nėra pilna versija: nėra dokumentų automatinio pildymo,
Excel kainynų importo, išsamaus tiekėjų valdymo, atitikties patikros ir AI
veiksmų. GGUF modelis neįtraukiamas.

## „GitHub Actions“

Darbo eiga `.github/workflows/macos-build.yml` automatiškai paleidžiama
įkėlus šios programos pakeitimus ir bando surinkti ARM64 `development`
versiją. `workflow_dispatch` leidžia pasirinkti `development` arba `full`;
rankinis paleidimas per GitHub sąsają prieinamas, kai šis failas yra
numatytojoje saugyklos šakoje. `full` sąmoningai baigiamas klaida, nes
pilnos versijos funkcijos dar neužbaigtos.

Sėkmingos bandomosios darbo eigos artefaktai: `KonkursuAI-arm64.dmg`,
`KonkursuAI-arm64.zip`, `TestResults` ir `BuildLogs`. Tesseract ir llama.cpp
paruošimas bandomas atskirai; klaidos matomos žurnaluose, bet netrukdo
sukurti bandomosios versijos. Programos nustatymai nurodo komponentų būseną.
Tesseract kalbų duomenys parsisiunčiami iš konkrečios `tessdata_fast`
versijos, o Homebrew formulių versijos išsaugomos kartu su komponentu.
Nei modelio kokybė, nei „Metal“ veikimas automatiškai negarantuojami.

## Vietinis kūrimas

Su pilnu Xcode:

```bash
macos/KonkursuAI/scripts/test.sh
macos/KonkursuAI/scripts/package-dmg.sh
```

Kompiuteryje su Command Line Tools ir macOS 26.5 SDK pati programa taip pat
gali susirinkti nurodžius SDK, tačiau XCTest bibliotekai vis tiek reikia
pilno Xcode:

```bash
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
  macos/KonkursuAI/scripts/package-dmg.sh
```

Išeitis: `macos/KonkursuAI/build/KonkursuAI.app` ir pagal vietinę
architektūrą pavadintas DMG. Programos parašas yra tik laikinas `ad hoc`:
Apple Developer parašo ir notarizavimo nėra, todėl macOS gali įspėti apie
nepatvirtintą kūrėją. Gamybiniam platinimui reikės atskiro Developer ID
pasirašymo, notarizavimo ir patikros proceso.

Numatytoji duomenų vieta – `~/Library/Application Support/KonkursuAI/`.
Vien izoliuotam bandomajam paleidimui galima nustatyti absoliutų kelią
aplinkos kintamuoju `KONKURSUAI_DATA_DIR`. Nustatymuose pasirinkite jau
turimą GGUF modelį; jei llama.cpp nebuvo įpakuotas, pasirinkite ir jo
vykdomąjį failą. Programa jų automatiškai neatsisiunčia.
