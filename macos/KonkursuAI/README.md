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

Apple M5 su 16 GB atminties nepriklausomame sintetinio teksto ir vieno PDF
bandyme Qwen3-4B pateikė tikrinamą citatą; Metal žurnale nurodyti 37 iš 37
GPU perduotų sluoksnių. Qwen3-8B keliais bandymais pakeitė citatos žodžius
ar lietuviškus simbolius, todėl patikra atsakymą atmetė. Tai nedidelis
funkcinis bandymas, o ne išsamus modelių kokybės palyginimas.

Tesseract OCR komponento paruošimo scenarijus įtraukia vietinį vykdomąjį failą
ir `lit`, `eng`, `osd` duomenis. Kai komponento nėra, tekstinių dokumentų
analizė gali tęstis, o OCR / modelio būsena rodoma nustatymuose.

## Analizė ir dokumentų pildymas

„Analizuoti ir paruošti pasiūlymą“ apdoroja konkurso dokumentus, ištraukia
laukus, medžiagas ir reikalavimus, ieško kainyno kandidatų ir
perskaičiuoja sąmatą naudodamas `Decimal`. Kainos automatiškai nepatvirtinamos;
rankiniu būdu patvirtintos reikšmės išsaugomos.

Laukų pasiūlymų citatos tikrinamos pagal išsaugotą dokumento tekstą. Reikšmė
turi būti aptinkama citatoje; skaičiai lyginami kaip `Decimal`. Konservatyvi
patikra gali atmesti teisingai performuluotas ar kitaip užrašytas reikšmes,
o žodžių sutapimas savaime neįrodo jų reikšmės kontekste: naudotojas turi
patikrinti kiekvieną pasiūlymą. Vienu metu gautos skirtingos to paties lauko
reikšmės pažymimos konfliktu. Medžiagos pavadinimas taip pat turi būti
citatoje; nepagrįsti kiekiai, vienetai, numeriai ir techniniai aprašymai
neišsaugomi kaip žinomi. Įjungus automatinį atnaujinimą, naujesnė to paties
failo versija gali atnaujinti nepatvirtintą reikšmę; kitų dokumentų
prieštaravimai pažymimi konfliktu.

„Kainynai“ priima CSV ir XLSX. XLSX importo metu naudotojas susieja pasirinktą
darbalapį ir stulpelius, įskaitant pasirenkamą ISO arba lietuviško formato
kainos galiojimo datą. Tuščios, netinkamos ir formulėmis apskaičiuotos
kainos neimportuojamos kaip nulis; praleistos eilutės ir jų langeliai pateikiami
importo ataskaitoje. Formulės praleidžiamos net esant saugomai rezultatų
kopijai, nes šios kopijos aktualumas nepatvirtintas. Ataskaitoje taip pat
rodomos atpažintos tarpinių sumų eilutės ir pasikartojančios antraštės.
Tiekėjų kontaktai saugomi atskiroje vietinėje SQLite
lentelėje. Medžiagų kainos paieška pateikia ir panašius pavadinimus, palygina
atpažintus matmenis mm, cm ir m bei kitus skaitinius parametrus. Neatitinkančių
matmenų, skaičių ar kainos vienetų pasirinkimas blokuojamas, trūkstami duomenys
pažymimi. Pozicijos lange atskiras mygtukas leidžia vietiniam modeliui pasiūlyti
galimus kainyno kandidatus pagal reikšmę. AI apdoroja įrašus grupėmis po dešimt,
todėl didelių kainynų paieška gali ilgai trukti. AI nepatvirtina nei kainos,
nei techninio atitikimo; jo pasiūlymai papildomai tikrinami taisyklėmis.
Šie AI kandidatai laikini. Atliekant bendrą analizę jie siūlomi neįkainotoms
pozicijoms su nurodytu vienetu, o peržiūrimi pozicijos lange. Jei valiuta
nežinoma, siūlomi įvairių valiutų kandidatai, bet pati valiuta neįrašoma.
Pasikeitus pozicijai ar kainynui, pasenusių pasiūlymų naudoti negalima.
Visą specifikaciją, gamintojo kodą ir galiojimą privalo patikrinti naudotojas;
skirtingų kainos vienetų kainos automatiškai nekonvertuojamos. Automatinė
Tiekėjų palyginimo pokalbio komanda tebenaudoja tik taisykles. Bendroje
analizėje vietinis modelis kiekvienai neįkainotai pozicijai peržiūri galiojančius
kainyno įrašus (nurodžius valiutą, tik jos), todėl analizė gali ilgai trukti.

Medžiagos savikaina saugoma atskirai nuo pardavimo kainos. Pozicijos redagavimo
lange galima įvesti pardavimo kainą arba pasiūlyti ją iš medžiagos savikainos
ir kiekvienam vienetui nurodytų darbo, transporto, papildomų, pridėtinių bei
rizikos išlaidų ir antkainio. Tuščios išlaidos yra nežinomos, todėl pilnos
vieneto kainos pasiūlymui reikia įrašyti visas, įskaitant nulines.
Preliminariai bendrai sąmatai taip pat būtina aiškiai įvesti visas jos
išlaidas, rezervą, antkainį ir PVM; nežinomi dydžiai nelaikomi nuliu.
Ši sąmata skaičiuojama tik EUR: kitų ar nežinomų valiutų savikainos
automatiškai nekonvertuojamos ir nesumuojamos.
Anksčiau išsaugotus bendros sąmatos parametrus reikia peržiūrėti, nes senesnė
versija galėjo automatiškai įrašyti numatytąsias reikšmes.
Rankinis masinis antkainio pasiūlymas skaičiuojamas tik nuo medžiagos savikainos;
į jį darbo, transporto ir kitos išlaidos neįtraukiamos.
Pardavimo kainą dokumentams reikia atskirai patvirtinti. Pakeitus poziciją,
savikainos dedamąsias, PVM ar pardavimo kainą patvirtinimas panaikinamas. Ankstesnėms
duomenų bazėms jis nenustatomas automatiškai.
Antkainį galima pasiūlyti kelioms nepatvirtintoms pozicijoms iš karto, o
pardavimo kainas patvirtinti masiškai tik peržiūrėjus sąrašą. Jau patvirtintos
kainos antkainio pasiūlymu neperrašomos.
Komanda „Pritaikyk 20 procentų antkainį“ atveria peržiūrą, kurioje antkainis
skaičiuojamas nuo visų žinomų vieneto išlaidų; pozicijos, kurioms trūksta
bent vienos išlaidų dedamosios, praleidžiamos.
Ji kainų nekeičia, kol naudotojas nepatvirtina pasiūlymų įrašymo; įrašytas
pardavimo kainas taip pat reikia patvirtinti atskirai. Agento antkainio
peržiūros ir įrašymo veiksmai registruojami su nurodytu procentu.

Patvirtintų pozicijų suma rodoma tik kai kiekviena pozicija turi patvirtintą
pardavimo kainą, kiekį ir vienodą valiutą; suma su PVM papildomai reikalauja
visų PVM tarifų. Tai dar nėra galutinio pasiūlymo patvirtinimas. Dabartinis
formų pildymas kuria tik naudotojo peržiūrimus juodraščius: automatinės galutinio
eksporto patikros ir slapto vidinio turinio aptikimo esamuose šablonuose nėra.
Prieš dalydamasis naudotojas turi patikrinti visą dokumento turinį.
Pildomos kopijos failo vardas turi baigtis `_juodrastis`; šis failo vardo
žymėjimas nėra dokumento turinio vandens ženklas ir neapsaugo nuo pervadinimo.
Formos peržiūroje galima išsaugoti ir atkurti patvirtintus laukų susiejimus.
Jie saugomi tik tam pačiam failo SHA-256 ir tik į turimus leidžiamus laukus;
pačios reikšmės, rankiniai įrašai ir kainos nesaugomi. Atkūrus naudojamos
dabartinės reikšmės, kurias prieš kuriant kopiją būtina peržiūrėti.

Mygtukas „Paruošti pasiūlymo paketo juodraštį“ sukuria septynis atskirus
aplankus pasirinktoje vietoje. Į juos nukopijuojami pagal kontrolines sumas
patikrinti originalai, vidaus analizė, vidinė sąmata ir trūkumų sąrašas.
Vidinės analizės aplanke taip pat pateikiamas įrašytų agento veiksmų žurnalas.
Paketas ir jo aplankai pažymėti kaip **nepateiktinas vidinis juodraštis**;
juose gali būti konfidencialios informacijos. Formos ir kvalifikacijos
dokumentai automatiškai nepridedami, užsakovo aplanke pateikiamas tik
įspėjimas. Tai nėra galutinio paketo eksportas net jei visos kainos patvirtintos.
Automatinis bendrųjų laukų siūlymas papildomai riboja savikainos, tiekėjų,
pelno, antkainio ir kainų raktažodžius; tai nėra išsami turinio apsauga.

Pokalbio komandos „Surask visas trūkstamas kainas“, „Palygink visų tiekėjų
pasiūlymus“ ir „Kas pasikeitė naujuose dokumentuose?“ vykdo registruotus
vietinius skaitymo veiksmus. Kainų palyginimas pateikia
kainyno kandidatus su techninių skirtumų įspėjimais, bet nepatvirtina kainų ir
neatlieka semantinės paieškos. Kiekvieno veiksmo būsena ir rezultatas saugomi vietinėje SQLite
lentelėje `agent_actions`. Komandos atpažįstamos pagal naudotojo įvestį, ne iš
dokumentų teksto. Registruotos analizės ir medžiagų ištraukimo komandos
paleidžia esamą analizės eigą; tą pačią viso konkurso eigą taip pat paleidžia
kiekių, reikalavimų ir konkurso laukų ištraukimo komandos. Excel, Word ir PDF komandos tik atveria
peržiūrą; eksportą naudotojas patvirtina atskirai. Kitų prašytų agento veiksmų
registras dar nebaigtas.
Komandos „Patikrink, ar įmonė atitinka reikalavimus“ ir „Kokių dokumentų dar
trūksta?“ pateikia išsaugotus reikalavimus su jų šaltiniais ir pagal raktažodžius
parinktus įmonės profilio įrašus. Tai tik peržiūros pagalba: profilio tekstas
nėra dokumento įrodymas, o tikroji atitiktis, dokumentų buvimas ir galiojimas
nenustatomi.
Komanda „Sukurk užduotis“ parengia reikalavimų patikros užduočių sąrašą su
šaltiniais. Jos įrašomos į SQLite tik po peržiūros ir patvirtinimo;
pakartotinai kuriant esamos užduotys ir jų būsena neperrašomos.
Versijų palyginimas parodo tik paskutinių dviejų to paties pavadinimo apdorotų
dokumentų skirtingas teksto eilutes ir jų vietas; jis neaptinka vien formatavimo,
eilučių eiliškumo ar pasikartojimų pasikeitimo.
Analizės paskutinis etapas ir klaidos išsaugomi SQLite kiekvienam konkursui.
Jei nepavyksta perskaityti atskiro dokumento ar ištraukti vienos rūšies duomenų,
kitų paruoštų dokumentų ir nepriklausomų etapų analizė tęsiama. Rezultatas
aiškiai pažymimas daliniu, klaidos pateikiamos naudotojui, o bendra sąmata
neskaičiuojama, kol analizė dalinė.
Analizuojama tik naujausia kiekvieno vienodai pavadinto dokumento versija.
Jei ji neperskaityta, sena versija automatiškai nepakeičia naujos.
Senesnės versijos šaltiniais pagrįsti laukai, medžiagos ir reikalavimai
paliekami nepakeisti ir pažymimi peržiūrai; kol jų yra, analizė laikoma daline.
Pasikeitus dokumentų rinkiniui analizės metu, ją reikia paleisti iš naujo.
„Pakeitimų centras“ palygina unikaliai pagal dalį ir pozicijos numerį susietas
dviejų paskutinių versijų medžiagas, pateikia šaltinius bei kiekio poveikio
prognozę be PVM, jei prekė, specifikacija ir vienetas nepasikeitė. Tokį
kiekio pakeitimą galima priimti atskirai po patvirtinimo: ankstesnė reikšmė
ir pasiūlymas išsaugomi SQLite istorijoje, o pardavimo kainą reikia patvirtinti
iš naujo. Vienareikšmiai susietų dar nepatvirtintų ir neįkainotų pasiūlymų
kiekis gali būti atnaujintas automatiškai; naudotojo atšauktas ar atmestas
pakeitimas pakartotinai automatiškai netaikomas. Pasiūlymą galima atmesti: ankstesnė reikšmė nekeičiama, bet jos
seną šaltinį vis tiek būtina peržiūrėti. Priėmimas ir atmetimas rodomi
sprendimų istorijoje. Sprendimą galima atšaukti, tik jei susijusios pozicijos
vėliau nepakeistos ir dokumento versija tebėra naujausia. Grąžinus ankstesnį
kiekį, pardavimo kainą reikia vėl patvirtinti, o senas šaltinis lieka pasenęs.
Esami dokumentai automatiškai neatnaujinami. Pagal unikalias pozicijas
parodomi galimi pridėjimai ir naujoje versijoje nerastos pozicijos; kadangi
ištraukimas gali būti nepilnas, tai nėra patvirtinti pakeitimai. Reikalavimų
tekstas lyginamas taip pat atsargiai: galimi nauji ar nerasti reikalavimai
rodomi atskirai, bet jų atitikmenys nesuporuojami automatiškai. Terminų
pasiūlymai rodomi, jei abiejose versijose yra po vieną skirtingą to paties
lauko reikšmę. Ankstesnės automatiškai pakeistų nepatvirtintų laukų reikšmės
taip pat paimamos iš istorijos; jei vienoje versijoje aptinkamos kelios
skirtingos reikšmės, pora nerodoma kaip vienareikšmis pakeitimas.
Vienareikšmį laukui pasiūlytą pakeitimą galima patvirtinti pakeitimų centre:
prieš įrašant dar kartą tikrinama lauko būsena, naujausia dokumento versija
ir citata, o ankstesnė reikšmė išsaugoma istorijoje.
Priminimai automatiškai neatnaujinami, o galutinė pasiūlymo
patikra dar neįgyvendinta.
Vidinio juodraščio patikrų faile papildomai išvardijami neparuošti naujausi
dokumentai, senų versijų ir su įkeltais dokumentais nesusieti šaltiniai, aptikti
laukų ir medžiagų bei galimi reikalavimų
pakeitimai. Ši ataskaita nėra išsami galutinio eksporto patikra.
Pertraukus programą, būsena parodoma, bet analizė automatiškai nepratęsiama.

„Pildyti formą“ prieš eksportą parodo laukų ir reikšmių peržiūrą, po to sukuria
atskirą dokumento kopiją:

- DOCX: pakeičia `word/document.xml` esančius `{{lauko_raktas}}` žymeklius.
  Vienos pastraipos žymeklis gali būti išskaidytas per kelis teksto fragmentus.
  Be to, siūlo riboto žinomų pavadinimų sąrašo tuščius lentelių laukus, pvz.,
  įmonės pavadinimą, kodą ar pasiūlymo sumą; susiejimus ir reikšmes reikia
  patikrinti. Atpažįsta ir tuščius ar Word pažymėtus vietaženkliu paprasto
  teksto turinio valdiklius su žinomu pavadinimu; užrakinti, susieti su
  duomenimis, sudėtiniai ir jau užpildyti valdikliai neliečiami. Tai
  taisyklėmis, o ne AI pagrįstas atpažinimas. Taip pat atpažįsta atskirą
  pastraipą `žinomas pavadinimas: _____`. Savavališkų laukų, kitų tipų
  turinio valdiklių ir kitokių pabrauktų vietų atpažinimo dar nėra.
- XLSX: sąsaja atpažįsta vienoje eilutėje esančias vienareikšmes pozicijos,
  pavadinimo, aprašymo, vieneto, kiekio ir vieneto kainos antraštes, parodo
  lentelę ir siūlo patvirtintas pardavimo kainas tik tiksliai sutapus visiems šiems
  duomenims. Darbalapių pavadinimai, tvarka ir XML failų vietos nustatomi
  pagal darbaknygės ryšius ir analizuojant XLSX, ir jį pildant; į darbaknygę
  neįtraukti XML failai nepildomi.
  Susiejimus naudotojas peržiūri ir prideda vienu mygtuku.
  Neatpažintus langelius galima pasirinkti rankiniu būdu; jie jau turi egzistuoti.
  Galimi teksto, skaičiaus, sveikojo skaičiaus, valiutos, procento ir datos
  tipai. Procentas įrašomas dalimi: `0,21` reiškia 21 %, jei langelio formatas
  procentinis. Datos įvedamos `YYYY-MM-DD` formatu. Esamus skaitinius formatus
  ir stilius reikia nustatyti šablone. Formulių langeliai atmetami, o atidarant
  skaičiuoklę prašoma perskaičiuoti formules. Formulių rezultatai iškart po
  eksporto paties programos neskaičiuojami.
- PDF: pildomi interaktyvūs teksto ir pasirinkimo (AcroForm) laukai. Vietinis
  OCR gali pasiūlyti vietas prie kai kurių aiškiai atpažintų žinomų laukų ir
  tuščių horizontalių linijų. Pasiūlymus reikia patikrinti ir pridėti ranka:
  jie gali būti netikslūs ar nepilni. Vietą galima koreguoti koordinatėmis arba
  spustelėjus PDF peržiūroje; pakeitus tekstą ar susiejimus peržiūrą reikia
  atnaujinti. PDF metaduomenimis pasuktiems puslapiams OCR vietų paieška
  netaikoma, apie juos pranešama. Pelės tempimo ir dokumento pasirašymo nėra.

Programa niekada nekeičia pasirinkto originalo. Dokumento peržiūra šiame
leidime rodo laukų reikšmes ir susiejimus prieš išsaugojimą; tai nėra pilnas
vizualus DOCX/XLSX puslapių maketo tikrinimas.

## „GitHub Actions“ surinkimas

`.github/workflows/macos-build.yml` pagal numatymą naudoja ARM64 `macos-26`
vykdiklį; paleidžiant rankiniu būdu galima pasirinkti ir `macos-15`. Darbo
eiga patikrina Xcode/Swift, vykdo XCTest ir sukuria `.app`, DMG bei ZIP
artefaktus.
`development` neįtraukia Qwen modelio ir leidžia tęsti, kai pasirenkami OCR
arba llama.cpp komponentai neprieinami; jų būsena rodoma programoje.

`full` variantas šiuo metu blokuojamas, nes dar nėra visos AI valdomos darbo
eigos ir dokumentų pildymo galutinio testo `scripts/test-full-end-to-end.sh`.
Kai jis bus įgyvendintas, darbo eiga jį vykdys ir papildomai reikalaus
Qwen3-4B Q4_K_M modelio SHA-256 patikros, Tesseract `lit+eng+osd`, llama.cpp
su Metal, sintetinio OCR testo ir realaus vietinio modelio ištraukimo testo.
Šie komponentai vieni patys neįrodo visų prašytų funkcijų parengties.

Artefaktų pavadinimai: `KonkursuAI-arm64-development.dmg/.zip` arba
`KonkursuAI-arm64-full.dmg/.zip`, taip pat `TestResults` ir `BuildLogs`.
`TestResults/Demo` ir `TestResults/Standalone` papildomai pateikia sintetines
užpildytas DOCX, XLSX ir PDF kopijas bei jų tuščius šablonus.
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

Nepriklausomas dokumentų pildymo testas naudoja tikrą programos Swift kodą,
SQLite, `openpyxl` ir `python-docx` (pastarieji reikalingi tik testams, ne
programos naudotojui):

```bash
python3 -m venv /tmp/konkursuai-test-venv
/tmp/konkursuai-test-venv/bin/pip install -r macos/KonkursuAI/Tests/Standalone/requirements.txt
PYTHON=/tmp/konkursuai-test-venv/bin/python \
  bash macos/KonkursuAI/scripts/test-document-fill-standalone.sh /tmp/konkursuai-test-output
```

Kiekvienam paleidimui pasirinkite naują tuščią išvesties aplanką. Testas
atpažįsta 50 sintetinių pozicijų, importuoja 45 kainyno įrašus į SQLite,
patikrina tikslius atitikmenis ir, imituodamas naudotojo patvirtinimą, įrašo
45 kainas į XLSX kopiją. Kitos penkios kainos lieka tuščios. Testas taip pat
atmeta formulių perrašymą, patikrina tipus, Word žymeklius ir saugius teksto
turinio valdiklius, PDF formą ir
pakartotinai atidaro išvesties dokumentus. Tai nėra visos AI valdomos
analizės ar visų galimų dokumentų formų atpažinimo testas.

Tikram vietinio modelio testui be XCTest galima nurodyti `llama-cli`,
GGUF ir pasirinktinai šio testo sugeneruotą PDF:

```bash
bash macos/KonkursuAI/scripts/test-local-model-standalone.sh \
  /kelias/iki/llama-cli /kelias/iki/modelio.gguf /tmp/konkursuai-test-output/Konkursas.pdf
```

Pasirinktiniame PDF teste ieškoma konkretaus sintetinio numerio `KAI-2026`;
kitiems dokumentams šis testas neskirtas. Tikrinama ne tik JSON struktūra,
bet ir netuščia pažodinė citata iš nurodyto puslapio.

Nepriklausomai patikrinti jau parengtą OCR komponentą galima taip:

```bash
bash macos/KonkursuAI/scripts/test-ocr-standalone.sh \
  /kelias/iki/OCR /tmp/konkursuai-ocr-testas
```

Komponente turi būti `bin/tesseract` ir `tessdata` su `lit`, `eng` ir `osd`
duomenimis. Testas naudoja lietuvišką tekstą, sintetines nuotraukas, pasuktus
vaizdus, skenuotą PDF, užimtos vietos atmetimą, apkirptą ir metaduomenimis
pasuktą PDF formą. Nustačius `KONKURSUAI_TEST_OFFLINE=1`, testas
vykdomas apribojus jo ir OCR proceso prieigą prie tinklo. EXIF orientacija
pritaikoma prieš siunčiant nuotrauką OCR varikliui.

Vietinis `.app` pasirašomas laikinu `ad hoc` parašu. Gamybiniam platinimui
reikia Developer ID pasirašymo, notarizavimo ir jų patikros.
