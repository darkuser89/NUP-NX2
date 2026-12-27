# Ajutor NUP Studio

## Primii pași <!-- start -->

Un container `.nup` poate conține jocul de bază, actualizări și conținut suplimentar (DLC). Fiecare pachet poate avea fișiere, titluri și coperte proprii.

### Ce vrei să faci?

1. **Răsfoiește colecția** · Apasă **⇧⌘O** și alege dosarul cu fișiere NUP. Scanarea include subdosarele și păstrează originalele intacte.
2. **Editează un joc** · Apasă **⌘O** sau trage un NUP în fereastră. Alege pachetul în partea de sus, apoi deschide **Conținut** sau **Metadate**.
3. **Creează un NUP** · Apasă **⌘N**, alege dosarul cu fișiere extrase, verifică datele propuse și salvează în afara dosarului sursă.
4. **Economisește spațiu** · Selectează jocurile în bibliotecă și alege **Convertește…**. Încearcă mai întâi Zstandard la nivelul 3 și păstrează originalele pentru comparație.

### Când se modifică originalul?

Pentru o previzualizare fără modificări, alege **Container → Diagnostichează sau repară un NUP…** cu **⇧⌘D** înainte de a deschide jocul. Închide fereastra dacă dorești doar să consulți rezultatul.

Deschiderea obișnuită poate corecta automat un UUID incorect, anumite probleme de sortare și ID-uri de titlu confirmate de `main.npdm`. Repararea metadatelor cere o confirmare separată.

**Aplică modificările** scrie în original. **Salvează ca…** creează un NUP nou. La conversia în serie există o opțiune separată pentru ștergerea definitivă a originalelor.

Caută **De revizuit**, **NAS** sau **LZ4B** în stânga. Căutarea include titlurile și textul capitolelor. Selectează un rezultat pentru a-l citi. Apasă **Esc** în câmpul de căutare pentru a-l goli.

## Bibliotecă și selecție <!-- library -->

### Acces offline și detectarea schimbărilor

Cu memoria cache activată, ultimele nume de fișiere, detalii și coperți mici rămân vizibile după deconectarea unității. Marcajul Offline indică datele salvate. Folosește filtrul pentru fișiere disponibile dacă vrei să lucrezi numai cu jocurile accesibile. Poți reîmprospăta manual după reconectare.

În **Configurări → Bibliotecă și rețea** alege un interval între 2 și 60 de minute pentru unitățile de rețea. Valoarea implicită este de 10 minute. După verificări lente sau eșuate, pauza crește până la două ore. Poți actualiza manual oricând. Chiar dacă dezactivezi monitorizarea, biblioteca salvată se încarcă la pornire. Sarcinile în curs au prioritate.

**Înregistrează accesările lente** este dezactivată implicit. Pentru a investiga întârzierile, activează opțiunea și filtrează în Consolă pe macOS după subsistemul de.local.nupstudio și categoria NAS. Se înregistrează operațiunea și durata pentru accesări de cel puțin două secunde, inclusiv pe unitățile locale. Numele și căile fișierelor sunt omise.

### Colecții, detalii și spațiu

În meniul de filtre creează o colecție inteligentă. Combină dimensiunea în GB, versiunea, compresia și metadatele lipsă. Jocurile trebuie să îndeplinească toate condițiile. De exemplu, poți grupa jocurile necomprimate de cel puțin 10 GB.

Selectează un joc și deschide panoul din dreapta pentru pachetele de bază, actualizări și DLC. Selectează două fișiere NUP disponibile pentru comparație. Verificarea rapidă folosește căile, dimensiunile și sumele de control salvate. Verificarea completă citește și conținutul.

În statistici deschide secțiunea pentru stocare. Estimarea economiei folosește la cerere mostre din jocurile RAW disponibile, cu Zstandard la nivelul 3. Dimensiunea finală poate varia.

Cu **⇧⌘O** adaugi unul sau mai multe dosare. Din meniul pictogramei cu dosar și plus poți adăuga sau elimina locații fără a șterge fișierele. Aplicația reține dosarele. Reconectează unitățile lipsă și apasă **⌘R**.

### Favorite și categorii

Selectează jocuri și deschide **Acțiuni** sau meniul contextual. Alege **Adaugă la favorite** sau **Categorii → Categorie nouă…**. Un fișier poate aparține mai multor categorii. Debifează o categorie pentru a elimina asocierea. Filtrul combină locația, favoritele, categoria și compresia. Asocierile sunt locale, pe baza căii fiecărui fișier.

### Statistici și comparație

Deschide pictograma graficului de lângă **Acțiuni** și alege biblioteca sau selecția. Jocurile sunt numărate după ID, iar pachetele DLC pentru fiecare NUP. Economia compară dimensiunea fișierelor extrase cu cea a NUP-urilor. **Versiuni** compară copii cu același ID. În listă sau în grila de coperți, apasă pe triunghiul galben pentru a vedea ce metadate lipsesc sau de ce nu au putut fi citite.

**Completează automat din NUP** citește datele aplicației și pictogramele originale. Completează în schiță titlul, editorul, versiunea afișată și coperta dacă lipsesc și sunt disponibile în NUP. Valorile existente se păstrează. Verifică schița și salvează cu **Aplică modificările**.

Apasă pe **Corectează metadatele…** pentru a deschide schița jocului. Dacă lipsește versiunea afișată, este selectată cea mai recentă actualizare disponibilă. Salvează cu **Aplică modificările**. Pentru erori de citire sau dacă lipsește doar ID-ul titlului, poți deschide diagnosticul.

Alege **Conținut identic → Compară conținutul**. Tipurile pachetelor, căile interne, dimensiunile și sumele de control identifică posibile potriviri. Doar acestea sunt verificate integral prin SHA-256. Numele fișierelor NUP, copertele, metadatele și compresia pot fi diferite. Pe NAS, citirea poate dura. Aplicația nu șterge duplicate.

### Redenumirea dosarelor și anularea modificărilor

**Acțiuni → Redenumește dosarele jocurilor** propune titlul din NUP. Verifică și confirmă lista. Dosarele principale, căile deschise sau rezervate și dosarele cu alte fișiere sunt omise. Fișierul .DS_Store din Finder este permis.

În **Acțiuni → Anulează redenumirea** poți alege dintre ultimele zece operații pentru fișiere și dosare. Verifică numele originale și confirmă. Istoricul păstrează doar căi și atribute. Fișierele modificate și destinațiile ocupate sunt omise.

### Găsește un joc

Numele și dimensiunile fișierelor apar primele. Titlurile, copertele și compresia se încarcă în fundal. O liniuță poate indica faptul că încă se citesc datele. Așteaptă puțin dacă folosești o unitate de rețea.

Apasă **⌘F** pentru a căuta după titlu, nume de fișier sau cale. Poți alterna între listă și coperte. După modificări în Finder, apasă **⌘R** pentru a scana din nou.

Combină căutarea cu **Filtru**. RAW arată doar fișiere complet necomprimate. Zstandard și LZ4B includ și containerele mixte care folosesc metoda aleasă.

**Doar ID-uri de titlu duplicate** compară ID-urile jocurilor de bază din toată biblioteca. Verifică versiunile, căile și DLC-urile înainte să ștergi ceva. Același ID poate corespunde unor conținuturi diferite.

### Cache bibliotecă

NUP Studio păstrează local căile, starea fișierelor, titlurile, ID-urile, versiunile, compresia, numărul de DLC-uri și coperțile mici între porniri. Verifică în continuare dosarele și proprietățile fișierelor și refolosește informațiile pentru fișierele nemodificate. Volumul trebuie să fie disponibil.

În **Configurări → Cache bibliotecă** poți dezactiva memorarea și citirea sau goli baza de date. Aceasta ocupă cel mult 64 MiB. Dacă un NAS returnează informații vechi, golește cache-ul și apasă **⌘R**. Jocurile și cache-ul de previzualizare din Finder rămân neschimbate.

### Nume de fișiere din metadate

Selectează unul sau mai multe fișiere NUP și alege **Redenumește…**. Verifică propunerile bazate pe metadatele actuale și debifează modificările nedorite. **Redenumește** aplică numele selectate în dosarele existente. Ultimul șablon folosit oferă și sugestia editabilă la crearea unui NUP. O poți dezactiva în **Configurări → Șablon de nume**, unde poți modifica și șablonul.

Șablonul implicit este **{title} [{id}] [{version}]-{codec}**. Adaugă **{dlc}** pentru numărul de DLC-uri, de exemplu **{title} [{id}] ({dlc} DLC)**. Extensia .nup se adaugă automat. Dacă lipsește titlul, folosește un șablon fără {title}.

Pe volumele SMB fără redenumire exclusivă, NUP Studio rezervă pentru scurt timp numele destinației cu un fișier sau dosar gol. Datele jocului nu sunt copiate. Nu modifica niciunul dintre nume de pe alte dispozitive în timpul operației.

Fișierele deschise, rezervate sau modificate între timp sunt omise. Se omit conflictele de nume și volumele fără redenumire sigură. Anularea oprește modificările viitoare. Fișierele deja redenumite își păstrează numele noi.

### Previzualizare cu tasta Spațiu

Selectează un NUP în Finder și apasă **Spațiu** pentru detalii despre titlu, copertă, editor, versiune, ID, pachete, actualizări, DLC-uri, compresie și dimensiune. Previzualizarea citește cel mult 5 MiB fără a extrage fișierele jocului. O liniuță la compresie indică faptul că tabelul de fișiere nu a putut fi evaluat complet în aceste limite. Funcția este independentă de miniaturile automate din Finder.

### Coperțile jocurilor în Finder

În lucru. Coperțile jocurilor în Finder sunt dezactivate temporar. Poți folosi în continuare bara de spațiu pentru previzualizare. Coperțile din bibliotecă rămân vizibile. Finder poate afișa în continuare miniaturile din cache.

### Selectează mai multe jocuri

Cu **⌘-clic** adaugi sau elimini un element. Cu **⇧-clic** selectezi un interval. **Selectează tot** marchează elementele vizibile. Verifică numărul înainte de a continua.

Deschide jocul cu dublu clic. **Înapoi la bibliotecă** sau **⌘2** păstrează selecția și poziția în aceeași colecție.

## Verifică metadatele <!-- metadata-check -->

**De revizuit** înseamnă că aplicația nu a putut compara sau corecta metadatele cu suficientă certitudine. Acest mesaj singur nu indică o deteriorare a jocului. Citește explicația de sub numele fișierului.

### Cum interpretezi rezultatul

Dacă vezi **89/89** verificate, 0 reparabile, 0 reparate și 31 de revizuit, verificarea s-a încheiat. Pentru 58 de fișiere nu s-au propus modificări. Celelalte 31 sunt marcate „De revizuit” sau „Eroare”. Niciun NUP nu a fost reparat.

**Fără modificări** · Comparația nu a identificat corecturi. Pentru conținutul jocului folosește **Verifică toate fișierele**.

**Reparabil** · Rândul arată pachetele și câmpurile pentru care există propuneri, de exemplu titluri lipsă sau coperte diferite.

**Reparat** · Aplicația a salvat modificările confirmate în fișierul original.

**Eroare** · Citirea, verificarea sau salvarea a eșuat. Verifică mesajul, conexiunea și permisiunile, apoi diagnostichează separat fișierul.

### Ce poți face

**Nu există date sursă pentru comparație.** Un NUP poate afișa un titlu și o copertă chiar dacă lipsesc sursele originale. Caută în **Conținut** fișierele `control.nacp` și `icon_*.dat` din pachetul potrivit. Poți alege un fișier NACP extern corespunzător în **Metadate → Citește din sursă**.

**Rulează mai întâi o diagnosticare separată a containerului.** Apasă **⇧⌘D**, verifică rezultatul și confirmă doar corecturile justificate. Repetă verificarea metadatelor.

### Repară fișierele selectate

1. În **Bibliotecă**, selectează fișierele NUP și apasă **Verifică metadatele**. Verificarea lasă fișierele intacte.
2. Alege **Ascunde intrările fără modificări** pentru a vedea mai ușor problemele. Filtrul schimbă doar afișarea.
3. Verifică propunerile. Butonul de reparare apare dacă există cel puțin un NUP reparabil. Aplică sau elimină modificările în așteptare și verifică din nou.
4. **Repară tot** scrie corecturile confirmate direct în originalele eligibile. Numărul din paranteze indică fișierele NUP vizate. Datele jocului rămân la locul lor. Anularea păstrează reparațiile deja încheiate.

## Titluri, limbi și coperte <!-- metadata -->

### Pictograme pe limbi și coperți lipsă

În Metadate deschide lista pictogramelor pentru a vedea imaginile, limbile și rezoluția. Pentru completare alege un NUP corespunzător sau un dump cu main.npdm. ID-ul titlului trebuie să coincidă fără ambiguități. Pictogramele originale ale jocului au prioritate. Se completează numai coperțile lipsă. Verifică previzualizarea, pregătește selecția și aplică modificările.

### Transferul metadatelor și al copertelor

În **Import și export**, salvează câmpurile text și titlurile localizate ca JSON. Pentru import trebuie să corespundă ID-ul titlului, tipul pachetului și versiunea internă. Valorile completate înlocuiesc datele din schiță. Câmpurile goale păstrează datele existente.

Exportă coperta principală sau localizată ca imagine separată. Pentru import folosește selectorul de imagini al copertei respective. Verifică schița și apasă **Aplică** pentru a actualiza NUP-ul.

Alege pachetul și deschide **Metadate**. Jocul de bază și actualizarea pot avea titluri, versiuni și imagini diferite.

### Citește datele originale

**Citește din sursă → Citește din acest pachet** completează câmpurile goale. Un fișier `control.nacp` poate furniza titlul, editorul, versiunea afișată și titlurile localizate. Fișiere precum `icon_German.dat` conțin pictograme pentru anumite limbi. Alte fișiere DAT pot fi date obișnuite ale jocului.

**Pictogramele originale au prioritate.** Ele pot înlocui copertele personalizate chiar și la o rezoluție egală sau mai mică. Dacă lipsește pictograma pentru o limbă, repararea păstrează coperta actuală a acelei limbi. Verifică previzualizarea.

Dacă există variante în `control/` și `control/Acd_1/`, verifică dosarul propus. Un NACP încorporat care corespunde sursei are prioritate. Actualizarea urmează ediția jocului de bază și citește propriile fișiere. Dacă alegerea este ambiguă, datele rămân intacte.

### Completează câmpurile lipsă

Folosește **Alege fișierul NACP…** pentru un fișier din sursa potrivită, **Alege imaginea…** pentru PNG sau JPEG și **Copiază coperta** între pachetele aceluiași NUP. În bibliotecă, **Pregătește coperta** adaugă imaginea la modificările în așteptare.

**Completează 14 limbi** folosește titlul și coperta curente pentru intrările goale. Traducerile și imaginile existente rămân intacte. Funcția nu traduce textele și nu activează alte limbi în joc.

**Versiune afișată** poate arăta 1.0.2 chiar dacă versiunea internă NCM este 0.0.0. Versiunea internă ține de identitatea pachetului și nu poate fi dedusă doar din textul afișat.

## Editare și salvare <!-- edits -->

Modificările tuturor pachetelor din NUP se păstrează împreună până la salvare. Poți schimba pachetul în timpul editării. Golirea unui câmp de text elimină valoarea la salvare.

### Înlocuiește un fișier

1. Selectează pachetul și dosarul destinație în **Conținut**.
2. Marchează fișierul vechi pentru eliminare. Numele apare tăiat. **Anulează eliminarea** îl păstrează.
3. Adaugă înlocuitorul cu același nume în același dosar. Un plus indică fișierele noi. Păstrează sursa neschimbată până la finalul salvării.

### Alege cum salvezi

**Aplică modificările (⌘S)** scrie toate modificările în original. Editarea metadatelor nu necesită reîmpachetarea jocului.

**Salvează ca… (⇧⌘S)** creează un NUP complet cu modificările tale și păstrează originalul. Ai nevoie de spațiu pentru toate datele jocului.

**Elimină** renunță la modificările nesalvate din toate pachetele. Salvările anterioare rămân valabile. Închiderea forțată poate pierde modificările nesalvate. Dacă salvarea este blocată, verifică mesajul, formatul câmpurilor și permisiunile.

## Verificare și reparare <!-- verify -->

### Verifică rezultatele

Comparația înainte și după arată modificările propuse înainte de reparare. Intrările neverificabile includ motivul. După verificarea completă poți căuta erori după cale, numărul pachetului sau mesaj. La creare, aplicația verifică automat fiecare fișier prin SHA-256 înainte de a publica rezultatul.

### Verificarea bibliotecii

În **Acțiuni**, alege **Verifică întreaga bibliotecă** sau **Verifică selecția**. Prima opțiune include și fișierele ascunse de filtre. Conectează toate unitățile și actualizează lista. Verificarea citește datele și raportează erorile fără reparații automate.

După o verificare reușită, aplicația compară identitatea fișierului, dimensiunea, marcajele de timp, antetul și jurnalele de recuperare. Pentru fișierele neschimbate afișează data ultimei verificări reușite. Pentru a depista erori ascunse ale discului, repetă verificarea completă a tuturor fișierelor.

Exportă CSV pentru foi de calcul sau HTML pentru browser. Raportul include toate rezultatele finalizate, indiferent de filtrele afișării, cu date, căi și detalii despre erori. Verifică informațiile personale înainte de distribuire.

### Ce verificare alegi?

**Verifică structura** din meniul **…** examinează organizarea containerului. Este utilă pentru o primă verificare rapidă.

**Verifică toate fișierele (⇧⌘R)** citește fișierele salvate, le decomprimă la nevoie și compară sumele SHA-256. Verificarea continuă după erori individuale. O structură de dosare imposibil de citit poate împiedica verificarea completă.

**Verifică metadatele** în bibliotecă compară titluri și coperte. Chiar și un joc cu 0 erori de fișier poate avea metadate incomplete.

### Analizează un rezultat

1. Alege **Container → Diagnostichează sau repară un NUP…** cu **⇧⌘D**. Poți folosi comanda și când deschiderea obișnuită eșuează.
2. Compară pachetul, calea și propunerea. `exefs/main.npdm` poate confirma ID-ul programului. `meta/*.cnmt` poate confirma tipul pachetului și versiunea internă. Numele fișierului singur nu este suficient.
3. Finalizează modificările în așteptare și repetă verificarea. **Repară selecția** scrie corecturile în original. Repararea nu poate reconstrui date de joc lipsă sau deteriorate.
4. Verifică apoi cu **⇧⌘R**. Consultă **Raport de verificare** și folosește **Selectează în lista de fișiere** pentru a localiza fișierele afectate fără a le șterge.

UUID identifică containerul, iar ID-ul de titlu identifică programul. Intrările RomFS existente pot fi reconectate când asocierea este unică. Dosarele cu adevărat goale rămân goale. Dovezile contradictorii blochează modificările nesigure.

## Extragerea unui NUP <!-- extract -->

**Extrage întregul fișier NUP… (⇧⌘E)** scrie toate pachetele într-un dosar nou. Alege o destinație cu spațiu pentru datele decomprimate. Aplicația verifică SHA-256 în timpul extragerii.

### De ce dosarul este mic?

Unele jocuri au puține fișiere în pachetul de bază. Dacă vezi doar 55 MB, compară dimensiunile decomprimate ale pachetelor. Actualizarea poate conține cea mai mare parte a jocului.

Caută jocul de bază în `base/`, actualizările în `updates/<versiune>/` și DLC-urile în `dlc/<ID titlu>/<index>/`. Pachetele rămân separate.

### Extrage o parte

Alege pachetul și folosește **Extrage doar pachetul selectat…** din meniul **…**. Alege **Extrage doar ExeFS…** pentru fișierele programului sau **Extrage doar RomFS…** pentru datele jocului, dacă dosarul există.

## Creare dintr-un dosar <!-- create -->

1. Apasă **⌘N** și alege dosarul principal sau trage-l în **Creare**. Fișierele trebuie să fie deja necriptate.
2. Verifică titlul, editorul, versiunea, pictograma și limbile. Aplicația citește datele NACP și imaginile corespunzătoare. Lasă ID-ul gol pentru citirea din `main.npdm`, dacă există. Un ID introdus manual are 16 caractere hexazecimale.
3. Alege RAW, Zstandard sau LZ4B și decide dacă păstrezi fișierele `.listing`. Folosește **Previzualizare dimensiune** pentru a estima spațiul.
4. Apasă **Creează container…** și salvează în afara dosarului sursă. Lasă fișierele sursă neschimbate până la final.

### Structura dosarelor

Baza poate conține direct `exefs/` și `romfs/` sau poate folosi `base/exefs/` și `base/romfs/`. Actualizările folosesc căi precum `updates/458752/romfs/`. Numărul reprezintă versiunea internă.

Dosarele DLC precum `dlc/040074a01bf13001/0/romfs/` includ ID-ul titlului și indexul. Sunt acceptate și `dlc-updates/` și `system/`.

Alege dosarul părinte comun pentru toate pachetele. Bazele goale sunt omise. Actualizările fără bază sunt marcate ca independente. Legăturile simbolice și fișierele speciale pot împiedica împachetarea.

## RAW, Zstandard și LZ4B <!-- compression -->

**RAW** păstrează datele necomprimate. Un NUP în format RAW rămâne un singur fișier. Pentru dosare și fișiere individuale folosește extragerea.

**Zstandard (ZSTD)** oferă nivelurile 1–19. Începe cu nivelul 3. Nivelurile mai mari pot necesita mai multă memorie și timp de procesare. Compară economia estimată cu durata unei probe.

**LZ4B** oferă compresie rapidă pe blocuri. ExeFS rămâne necomprimat. Economia depinde de conținut.

### Compresie mixtă și estimări

Fișierele care nu se micșorează pot rămâne RAW. Combinațiile RAW cu Zstandard sau RAW cu LZ4B sunt rezultate normale.

**Estimează nivelul** compară până la patru eșantioane Zstandard cu nivelurile 1–19. **≈ 10** indică o potrivire cu nivelul 10. Alte setări ale codificatorului sau mai multe potriviri pot împiedica o concluzie precisă.

**Previzualizare dimensiune** folosește eșantioane din cel mult șase fișiere mari pentru ieșirile comprimate. Blocurile comune și diferențele dintre fișiere influențează rezultatul.

## Conversie individuală și în serie <!-- batch -->

### Extinde o serie în curs

Trage alte fișiere NUP din Finder în seria curentă. Folosesc compresia aleasă și intră la finalul cozii. Pentru destinații individuale alege un loc de salvare. Originalele adăugate ulterior se păstrează chiar dacă ai aprobat anterior ștergerea.

La final poți închide aplicația sau pune Mac-ul în repaus doar pentru seria curentă. Implicit nu se execută nicio acțiune. Este necesară cel puțin o conversie reușită și terminarea seriei fără erori. Ai 30 de secunde pentru a anula acțiunea.

### Creează o copie convertită

Finalizează modificările în așteptare și alege **Container → Convertește compresia…**. Alege formatul și un nume liber. Conversia individuală păstrează originalul. Numele propus înlocuiește sufixele vechi, astfel încât `Joc-RAW-ZSTD.nup` devine `Joc-LZ4B.nup` pentru LZ4B. Aplicația detectează compresia din conținut.

### Convertește biblioteca în RAW

1. Șterge căutarea și filtrele, alege **Selectează tot** și verifică numărul.
2. Alege **Convertește…** și RAW. Fișierele integral RAW rămân vizibile și sunt omise. Cele mixte se convertesc integral în RAW.
3. Alege **Lângă original**, **Un singur dosar** sau **Alege pentru fiecare fișier**. Verifică fiecare cale. Destinațiile existente se păstrează.
4. Pornește conversia. Aplicația procesează coada în ordine și verifică datele. Consultă rezultatul fiecărui fișier.

### Ștergere definitivă

**Șterge definitiv originalele după verificarea reușită** este dezactivată la o serie nouă. Dacă activezi opțiunea și confirmi o dată pentru întreaga serie, fiecare original este șters definitiv **fără a trece prin Coș** imediat după salvarea și verificarea rezultatului. Regula se aplică și când rezultatul este mai mare.

Fișierele omise și cele cu erori își păstrează originalele. Anularea nu recuperează fișierele deja șterse. Lasă opțiunea dezactivată dacă vrei să compari rezultatele personal.

## Performanță și spațiu liber <!-- performance -->

### Grafice și limită NAS

Graficele arată până la 60 de secunde. 100% CPU reprezintă un nucleu ocupat complet. Memoria aplicației este afișată în MiB. Debitul indică datele procesate sau activitatea de citire și scriere a aplicației. Alege fereastra compactă pentru sarcini lungi.

În Configurări, la Bibliotecă și rețea, alege limita NAS pentru citirea și scrierea cumulată a datelor în MB/s. Zero dezactivează limita. Se aplică de la următoarea sarcină. Celelalte aplicații nu sunt afectate.

Deschide **Configurări → Performanță** cu **⌘,**. Schimbările se aplică următoarei operațiuni.

**Eco** folosește cel mult două fire de execuție. **Echilibrat** folosește până la opt. **Performanță maximă** poate utiliza toate nucleele disponibile. **Personalizat** permite alegerea firelor și a bugetului RAM.

Bugetul estimat pentru firele Zstandard este limitat la un sfert din memoria fizică. Restul aplicației folosește memorie suplimentară. Modul de consum redus din macOS limitează implicit firele la două.

### Viteză și timp rămas

Zstandard poate comprima în paralel fișiere individuale de la 16 MiB, respectiv 32 MiB la nivelurile 17–19. Fișierele mici, viteza conexiunii NAS și verificarea pot limita utilizarea procesorului. Aplicația procesează câte un NUP.

**MB/s** măsoară volumul datelor necomprimate procesate. Aplicația estimează timpul pentru fișierul curent și pentru întreaga serie. O liniuță este normală la începutul unei etape.

### Spațiu și repaus

Înainte de fiecare NUP se verifică spațiul liber. Originalul ocupă spațiu până la salvarea și verificarea rezultatului. Un NUP RAW poate fi mult mai mare. Dacă NAS-ul nu raportează capacitatea, verifică spațiul pe unitate.

**Împiedică repausul automat** menține Mac-ul activ pe durata împachetării, conversiei și verificărilor aferente. Ecranul se poate stinge. Închiderea capacului sau activarea manuală a repausului poate întrerupe operațiunea.

## Pauză, coadă și NAS <!-- resume -->

**Pauză** oprește procesarea la următorul punct potrivit. Un acces la rețea poate întârzia pauza. **Continuă** reia operațiunea. **⌘.** o anulează.

### Continuă după repornire

1. Alege **Salvează pentru mai târziu** la pregătirea seriei. Pornirea conversiei salvează automat sarcinile neterminate pe Mac.
2. Reconectează unitățile și alege **Reia coada …** în bibliotecă. Verifică sursele și destinațiile, mai ales dacă ai schimbat biblioteca.
3. Pornește din nou seria. Dacă rezultatul lipsește, conversia începe de la zero. Un fișier deja scris care corespunde sarcinii poate fi verificat din nou. Ștergerea originalelor necesită o nouă confirmare.

**Elimină** în zona cozii șterge doar lista de sarcini salvată. Rezultatele terminate rămân disponibile.

### Conexiune NAS întreruptă

Pentru erori de conexiune recunoscute, aplicația așteaptă și reîncearcă de cel mult cinci ori. Reconectează dosarul partajat în Finder la aceeași cale. Aplicația nu păstrează datele de autentificare NAS.

Pe SMB, fișierul rezultat poate fi vizibil în timpul scrierii. Așteaptă verificarea înainte să îl deschizi sau să îl muți. Anularea obișnuită curăță rezultatele incomplete. După o întrerupere neașteptată, aplicația verifică toate căile înregistrate la pornire, la conectarea unei unități și la revenirea din repaus. Elimină doar rezultatele incomplete pe care le poate identifica sigur ca fiind proprii.

## Rezolvarea problemelor <!-- troubleshooting -->

### Originalul a fost modificat

Modificările pregătite sau previzualizarea se bazează pe o versiune mai veche. Oprește scrierile simultane, așteaptă sincronizarea și notează valorile nesalvate înainte să renunți la ele. Redeschide fișierul NUP și verifică din nou.

### Fișier protejat sau eroare la jurnal

Apasă **⌘I** în Finder. Verifică blocarea, drepturile de scriere ale fișierului și dosarului, spațiul liber și conexiunea NAS. Aplicația trebuie să creeze un mic jurnal de recuperare lângă NUP. Redeschide după schimbarea permisiunilor.

### Conflict NPDM sau date de limbă ilizibile

Dacă programul și câmpul de metadate se contrazic, verifică ambele căi și sursa. Numele unui fișier nu confirmă ID-ul de titlu. Dacă formatul vechi poate fi identificat sigur, aplicația poate propune repararea metadatelor.

Păstrează lista de limbi neschimbată pentru a conserva datele ilizibile. Verifică întâi eventualele corecturi propuse, apoi titlurile și pictogramele fiecărei limbi.

### Fișier deteriorat sau reparare întreruptă

Pentru erori SHA-256 sau de decomprimare, notează pachetul și calea din **Raport de verificare** și verifică sursa. O modificare de metadate nu poate înlocui conținutul lipsă.

După o reparație întreruptă, lasă fișierul NUP și jurnalul împreună sub numele originale. Restabilește conexiunea și deschide NUP-ul în mod obișnuit pentru a permite recuperarea.

## Tastatură și afișare <!-- shortcuts -->

În Configurări poți personaliza scurtăturile pentru 14 comenzi. Combinațiile rezervate sau duplicate sunt blocate. Mai jos sunt combinațiile implicite.

### Servicii Finder și activități

Fă clic dreapta pe unul sau mai multe NUP-uri în Finder și alege **Servicii**. Conversia deschide opțiunile de lot. Verificarea recitește integral selecția. Extragerea solicită destinația și creează câte un subdosar nou cu sufixul -Dump. Pentru nume identice folosește destinații diferite. Dacă lipsește un serviciu, verifică scurtăturile pentru servicii din configurările tastaturii în macOS.

În configurări poți controla progresul în Dock, afișarea opțională în bara de meniu și notificările. Apasă procentajul din bara de meniu pentru a aduce activitatea în față. macOS solicită permisiune pentru notificări.

În **Actualizări**, caută manual sau activează verificarea automată. La activare, aplicația consultă GitHub cel mult o dată pe zi. Deschide pagina versiunii și decide dacă dorești descărcarea și instalarea.

### Navigare

**⌘1 · ⌘2 · ⌘3** deschid Container, Bibliotecă și Creare. **⌘O** deschide un NUP. **⇧⌘O** alege biblioteca. **⌘N** deschide Creare.

**⌘F** activează căutarea. **⌘R** scanează biblioteca din nou.

### Editare și verificare

**⌘S** aplică modificările în original. **⇧⌘S** salvează un NUP nou. **⇧⌘D** deschide diagnosticarea. **⇧⌘R** verifică toate fișierele. **⇧⌘E** extrage toate pachetele.

**⌘.** anulează operațiunea curentă. **⌘W** închide fereastra activă.

### Ajutor și limbă

**⌘?** sau **Ajutor → Ajutor NUP Studio** deschide ghidul. Semnul întrebării de la verificarea metadatelor deschide explicația rezultatelor.

**⌘,** deschide configurările. Activează **Comenzi mai mari** sau alege **Limba aplicației**. Ghidul funcționează offline și urmează limba aplicației, în română, germană sau engleză.

Începând cu macOS 26, comutatorul **Liquid Glass** din **Vizualizare** controlează simultan fereastra principală, bara laterală, ferestrele pop-up și dialogurile. Modificarea se aplică imediat. Apasă pe **Previzualizare** pentru a vedea un exemplu de fereastră pop-up. În bibliotecă se pot distinge culorile unei coperte deja încărcate, fără citiri suplimentare de fișiere. Aspectul standard rămâne activ când transparența este redusă sau contrastul este mărit.
