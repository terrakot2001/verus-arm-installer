# Terra Android v0.6 – Android 13 r5 (TEST POD NADZOREM)

Instalator dla **Samsung Galaxy A20e / SM-A202F, Android 13 (SDK 33), Termux ARM64**.
Nie wgrywa firmware, domyślnie nie używa roota ani Magiska, nie zmienia SELinux, zabezpieczeń
termicznych, emulacji baterii ani ustawień ADB Wi-Fi. Nowy instalator nie migruje działających
workerów v0.4/v0.6. Osobny aktualizator r4 obsługuje zgodne r2/r3. Wszystkie nowe instalacje zaczynają **od 0 wątków**. W r5 po jednorazowej zgodzie autostart trwa także po restarcie.
Domyślny limit 8 wątków, start 1 po ręcznej zgodzie, przyrost o jeden wątek
co najmniej co 120 s. Pierwsze obciążenie tylko pod nadzorem. Te progi nie są certyfikacją bezpieczeństwa.

## Obsługa ROM-ów
- crDroid / LineageOS 20 / AOSP / GSI i inne ROM-y Android 13: wykrywanie według SDK
  i kodu urządzenia a20e/a20eea (również vendor), nie nazwy ROM-u. Nazwy marketingowe
  mogą się różnić. Niezgodny znany model Samsung jest odrzucany.
- Żądanie lokalnego `dumpsys thermalservice` z Termuksa. Tylko bieżąca sekcja HAL,
  z potwierdzonym brakiem override, globalnym statusem i czujnikami typu CPU.
  Bierzemy maksimum ze wszystkich czujników CPU, także przy jednym lub wielu czujnikach
  o nietypowych nazwach. GPU, SKIN, czujniki cache i nieopisane strefy sysfs NIE są
  zamiennikami CPU. Nie ma sztucznego AP/REALBAT.
- Bateria: preferowane lokalne `dumpsys battery` (odrzuca m.in. UPDATES STOPPED),
  alternatywnie Termux:API, gdy natywna usługa jest niedostępna. Przy błędnym/
  symulowanym natywnym odczycie nie przechodzi automatycznie na API. Samo API nie
  dowodzi, że bateria jest fizycznie obecna ani że firmware nie emuluje odczytów.
- Trzy poprawne próbki, z których powstaje profil (fingerprint, źródło BAT i komplet CPU).
  Zmiana fingerprintu przy restarcie, zmiana zestawu CPU, błąd lub timeout => brak zgody
  na kopanie. Nie zmieniamy źródła podczas pracy. Utrata zasilania zatrzymuje miner; r5 w trybie auto wznawia po powrocie i stabilizacji. Utrata danych pod obciążeniem blokuje.
- Warianty bez czytelnej lokalnej telemetrii nie są obsługiwane. Skrypt nie próbuje
  uzyskać roota, zgadywać jednostek ani korzystać z odczytów ADB jako zamiennika.
  Testy są symulacjami różnych formatów, nie potwierdzeniem działania na każdym ROM-ie.

## 1. PC (CachyOS)
Nowy telefon, autoryzowane ADB (USB lub sparowane Wi-Fi). Uruchom:
```bash
adb devices -l
bash prepare-v06.sh auto ADB_ID
```
Zastąp ADB_ID identyfikatorem konkretnego telefonu z listy. Zamiast auto można podać
wolny numer 1–20. Auto wybiera wolny 2–20 z lokalnego rejestru. Sprawdź również
telefony niezarejestrowane. Program potwierdzi serial, SDK, model, ROM i ABI,
nie nadpisze istniejącej rejestracji. Po potwierdzeniu nada tylko DUMP, umożliwiające
odczyt diagnostyczny. Jeżeli nie ma Termux i Termux:Boot, spróbuje użyć wcześniej
zweryfikowanej pamięci cache farmy. Gdy jej nie ma, zainstaluj oficjalne aplikacje
z tego samego źródła (np. F-Droid). Nie odinstalowuje aplikacji ani danych.
Numer zostaje zarezerwowany dla serialu i firmware w
`~/.config/verus-farm/pending-v06/NR`. Powtorzenie z tym samym numerem (lub auto)
używa tej samej rezerwacji; inne telefony nie mogą jej przejąć.
Rezerwacja nie tworzy jeszcze wpisu SSH. Nie usuwaj rezerwacji na ślepo.
Instalator nie dotyka starych stagingów w Download.

## 2. Telefon — prywatna pamięć Termuksa (r5)
Preferowane USB. Po potwierdzeniu prepare uruchamia tymczasowy serwer tylko na
loopback PC i `adb reverse --no-rebind` tylko dla wybranego telefonu. Generuje
jednorazowy adres i polecenie Termuksa z SHA256 archiwum. PC czeka do 15 minut.
Otwórz Termux:Boot raz, następnie Termux. Wklej **całą wydrukowaną komendę**.
Paczka trafia do nowego prywatnego katalogu `~/.terra06-download.*`, a nie do
`/sdcard`. Nie trzeba nadawać uprawnień do pamięci współdzielonej ani używać roota.
Przed rozpakowaniem sprawdzany jest hash archiwum, po rozpakowaniu manifest.
Po potwierdzeniu transferu PC zamyka serwer i usuwa tylko własne przekierowanie.
Po przerwaniu powtórz prepare dla tego samego numeru. Nie nadpisuje starych danych.
Paczka zawiera wyłącznie publiczny klucz farmy, nie prywatny.
Jeśli firmware odrzuca adb reverse, zatrzymaj instalację i zgłoś błąd; nie zmieniaj
uprawnień systemowych na siłę.

Instalator potwierdza w Termux zgodność urządzenia i fingerprintu z PC, pyta o
potwierdzenie portfela, poola i pakietów, instaluje brakujące zależności (bez pełnej
aktualizacji Termuksa). Odczytuje czujniki i zapisuje profil. Jeżeli natywny BAT jest
niedostępny, potrzebny jest Termux:API z tego samego źródła oraz pakiet
`pkg install termux-api` — otwórz aplikację i ponów. Jeśli profil nie przechodzi,
prześlij dokładny komunikat; nie uruchamiaj minera ręcznie.
Następnie pobiera oficjalny instalator Primo przez HTTPS i prosi osobno o zgodę.
Wyświetlona suma instalatora jest informacyjna, nie jest przypiętym hashem.
Upstream deklaruje weryfikację sum binarium; wymagany jest Primo >=1.1.1.
Może zainstalować binarium na PATH; instalator kopiuje je do katalogu prywatnego,
jeśli upstream nie użył żądanego katalogu. Nie nadpisuje istniejącego Primo.
Uwaga: domyślny publiczny portfel jest portfelem dotychczasowej farmy Terra.
Można podać VERUS_WALLET/VERUS_POOL przed uruchomieniem; odczytaj wartości przed TAK.

Instalacja jednej instancji runit: standardowy start-services.sh Termuksa jest
zastępowany wersją z flock i weryfikacją PID, stary profil zapisany jako
start-services.sh.terra-original. Nie nadpisujemy niestandardowego profilu ani
nie zabijamy działającego nadzorcy. Po aktualizacji pakietu termux-services sprawdź,
czy profil nadal jest wersją Terra. W razie błędu nie kasuj częściowej instalacji
w ciemno. Wyślij status; kopanie pozostaje rozbrojone.

## 3. Rejestracja i monitor
```bash
~/verus-android/ctl status
~/verus-android/ctl probe
```
Oczekujemy reason OBSERVE_ONLY, armed false, good_samples 3, 0 wątków (lub komunikatu
ochronnego, jeśli zasilanie/temperatura nie pozwalają na start). Sprawdź niezależnie
fizyczną baterię (nie stosuj tego profilu bez ogniwa), czujniki, chłodzenie i zasilanie.
Status GOOD to raport systemu, a nie test kondycji baterii.
Po udanej instalacji r5 Termux wypisze konkretną komendę rejestracji PC:
```bash
bash register-v06.sh NR ADB_ID LOGIN
```
Adres IP z wlan0 jest pobierany przez ADB. Telefon powinien być w sieci farmy.
Przed zaakceptowaniem SSH porównaj odcisk hosta z tym wydrukowanym w Termuksie.
Istniejąca instalacja r2: NIE instaluj ponownie. Zamiast tego użyj
`bash register-v06.sh --adopt-r2 NR ADB_ID LOGIN`; skrypt sprawdzi metadane starej
paczki w Download przez ADB i zarejestruje telefon bez zmian w Termuksie.
Jeśli IP nie jest jednoznaczne, można podać cztery argumenty NR ADB_ID IP LOGIN.
Panel:
```bash
bash panel-v0.2/uruchom.sh
```
Panel v0.5 (katalog panel-v0.2) obsługuje v0.4, stare v0.6 oraz Android13-r2/r3/r4/r5.
Nie steruje pracą, używa istniejącego farm-access.sh. Przed uruchomieniem nowego
panelu zamknij stary.

## 4. Pierwszy test POD NADZOREM
Przed uzbrojeniem wykonaj restart Androida, sprawdź status, SSH, licznik runsvdir
(`adb -s ADB_ID shell 'ps -A | grep runsvdir'` — oczekujemy jednego nadzorcy Termuksa)
i sprawdź odczyty niezależnym termometrem w trakcie krótkiego kontrolowanego testu.
Nie pozostawiaj testowego telefonu bez nadzoru. Jeżeli odczyty nie reagują na zmianę
obciążenia, występują błędy lub przegrzewanie, przerwij.
```bash
~/verus-android/ctl arm
```
Wyłącznie po świadomym TAK i 3 poprawnych chłodnych próbkach. Tryb arm jest jednorazowy; po restarcie traci zgodę. Po zweryfikowaniu telefonu wybierz ctl auto-on (opis poniżej).
Ochrona CPU: redukcja przy 72°C, STOP przy 75°C lub statusie >=2; BAT redukcja przy
40°C, STOP przy 42°C; wymagane raportowane zewnętrzne zasilanie, poprawna bateria,
min. 30%, BAT >=10°C. Interwał nominalnie 5 s; odczyty maks. 4 s każdy. Program nie
zastępuje sprzętowego zabezpieczenia. Bateria uszkodzona lub spuchnięta => nie uruchamiaj.
Natychmiastowe polecenia zatrzymania:
```bash
~/verus-android/ctl disarm
~/verus-android/ctl stop
```
Migracji v0.4 i profili bez baterii nie wdrażamy bez odrębnej weryfikacji. Nie usuwaj istniejących
danych, aby wymusić instalację.


## 5. Aktualizacja już działającego Android13-r2/r3 do r4
Nie uruchamiaj ponownie prepare ani install-phone dla zarejestrowanego telefonu.
Pobierz `upgrade-full-v06.py` z przypiętego commitu i sprawdź jego sumę SHA256 z
manifestu. Uruchom w lokalnym Termuksie `python3 upgrade-full-v06.py NR`.
Aktualizator akceptuje tylko znane sumy controller.py i ctl r2/r3, sprawdza worker,
zatrzymuje usługę i zachowuje trzy oryginalne pliki w prywatnym katalogu kopii.
Zwiększa wyłącznie limit do 8 i aktualizuje obsługę zakresu 1–8 w kontrolerze i ctl.
Nie zmienia profilu czujników, kluczy, portfela, poola, logów ani ochrony termicznej.
W razie błędu próbuje przywrócić pliki i pozostawia usługę wyłączoną; nie uzbraja
minera. Po sukcesie kontroler obserwuje przy 0 aktywnych wątkach.
Ręcznie uzbrój dopiero po sprawdzeniu czujników i sprawnej baterii. Kontroler
będzie zwiększać obciążenie tylko przy bezpiecznych odczytach. Nie zostawiaj
pierwszego testu bez nadzoru. Nie ma gwarancji osiągnięcia 8 wątków.


## r5 – docelowa automatyka (tylko na zweryfikowanym telefonie)
Aktualizacja istniejącego r4: pobierz upgrade-r5-v06.py z przypiętego commitu i sprawdź SHA256 przed uruchomieniem.
Na workerze 12: `python3 upgrade-r5-v06.py 12 --cap 1872000 --auto`.
Skrypt sprawdza dokładne sumy plików r4/r5, zachowuje konfigurację, logi, SSH i profil; wykonuje kopię i przy błędzie przywraca r4 w stanie STOP.
Limit 1872000 kHz dotyczy tylko policy6 (CPU6/7); nie zwiększa niższej wartości.
Bez prawa zapisu/odczytu kontroler **nie udaje ustawienia limitu**: FREQ_LIMIT_UNVERIFIED, 0 wątków.
Opcjonalne istniejące, autoryzowane su: `ctl stop`, `ctl frequency-set 1872000 root`, `ctl start`, `ctl auto-on`. Nie instaluje roota.
Po zapisaniu zgody nie trzeba ponownie uzbrajać po zwykłym restarcie. `ctl stop` wyłącza usługę, `ctl start` przywraca pracę zgodnie z zapisaną zgodą; `ctl auto-off` usuwa zgodę.
Start po 30 s stabilnych próbek, od 1 wątku; zwiększanie co najmniej co 120 s do 8. CPU od 72°C redukcja, 75°C STOP; BAT 40°C redukcja, 42°C STOP.
Po twardym STOP co najmniej 120 s przerwy oraz 30 s poniżej 68°C CPU i 38°C BAT; ponowny start od 1.
Dwa twarde zdarzenia w 30 min albo utrata odczytu/nieprawidłowy stan baterii podczas kopania powodują trwałą blokadę. Po usunięciu przyczyny i sprawdzeniu chłodzenia: `ctl clear-trip`, `ctl auto-on`.
Limity są konserwatywną polityką testową, nie specyfikacją producenta. Nie pozostawiaj nowego firmware bez nadzoru, dopóki chłodzenie i pomiary nie są zweryfikowane.
