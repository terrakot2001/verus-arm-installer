# Terra Farma v0.6 — A20e / Android 13 TEST

**Jeden nowy telefon, tryb obserwacji, bez automatycznego kopania przy instalacji.** To aplikacyjny kontroler, nie firmware. Działające telefony z Android 11/v0.4 pozostają bez zmian. Nie uruchamiaj tego na nich, ani na telefonie z uszkodzoną grafiką. Kod bazuje na oryginalnym `install-android.sh` v0.4 z repozytorium terrakot2001/verus-arm-installer, commit 768becf93f9731badfcef2a038eea8b51bd4d23e, SHA256 4a5ff9b85882cf3ae5b641050b0ced3e23a832e86de896fe5036029f1ae920e4 (zgodna z przesłanym provision-phone.sh). Moduł farm-access.sh jest dokładnie przesłaną wersją v0.1. Zachowano usługę verus-android, katalog ~/verus-android, logi runit, polecenia ctl, SSH z kluczem na porcie 8022 oraz format raportów. Wersja v0.5 preview była diagnostyką autostartu jednego innego telefonu przez Magisk; nie przenosimy tego modułu.

## 1. Stan urządzenia
Test na jednym urządzeniu potwierdził Termux, Termux:Boot, Termux:API, DUMP, narzędzia Pythona i SSH, działające lokalne `/system/bin/dumpsys thermalservice` (CPU0/CPU1 = 39°C, status 0) oraz `termux-battery-status` (28°C, GOOD, PLUGGED_USB, 100%). Nie używamy pamięci podręcznej HAL (57°C), nie podstawiamy AP ani REALBAT. Nie ma pewności, że CPU0 i CPU1 reprezentują niezależne czujniki lub najgorętszy punkt. Zgłoszenie GOOD nie jest testem kondycji zużytego ogniwa. Jeśli bateria jest uszkodzona, spuchnięta albo niestabilna, przerwij; nie uruchamiaj minera. Profil NIE jest dla zasilania bez baterii. Zewnętrzny nadzór sprzętowy nadal wskazany.

## 2. Przygotowanie na CachyOS (bez zmian w działającej farmie)
Rozpakuj ZIP, przejdź do katalogu Terra_Farma_v0.6_A20e_test. Telefon pod USB, debugowanie autoryzowane. Polecenie:
```bash
bash prepare-v06.sh auto ADB_ID
```
`auto` wybiera pierwszy wolny numer 2–20 w istniejącym rejestrze, zapisanych serialach i known_hosts; sprawdź ręcznie, czy nie ma anonimowych/niezarejestrowanych telefonów z tym numerem. Numer można podać jawnie zamiast auto. ADB_ID oznacza identyfikator z adb devices -l. Skrypt nie przypisuje numeru w rejestrze, weryfikuje model, Android, obecność trzech APK, istniejący klucz publiczny i nie nadpisuje istniejącego katalogu na telefonie. Nie kopiuje prywatnego klucza. Wymaga dotychczasowych kluczy farmy; jeśli ich nie ma, przerwie. Zapisuje tylko pliki instalacyjne w Download/terra-v06-NR.

## 3. W Termux (scrcpy)
Wykonaj:
```bash
termux-setup-storage
```
Zezwól na dostęp do plików. Następnie wklej polecenie **wydrukowane przez prepare-v06.sh**, np. gdy otrzymasz worker 3:
```bash
bash /sdcard/Download/terra-v06-3/install-phone.sh
```
Sprawdź numer, publiczny adres wypłat VRSC z dotychczasowej konfiguracji i pool, potwierdź TAK. To projektowy instalator farmy Terra: domyślny adres wypłat jest adresem właściciela tej farmy (już używanym w repozytorium); inni użytkownicy muszą dostosować adres w installerze przed uruchomieniem. Instalator pobierze oficjalny instalator Primo (HTTPS), wyświetli sumę i poprosi drugi raz o świadomą zgodę. To suma informacyjna; upstream weryfikuje pobierane binarium. Primo musi mieć wersję >=1.1.1. Nie uruchamia kopania. Instalator sprawdza aktualny odczyt, instaluje pliki wyłącznie na świeżym a20e Android13 i włącza kontroler oraz niezależną usługę SSH identyczną jak w v0.4. Brak arm oznacza 0 wątków. Przy błędzie nie kasuj katalogów ani nie uruchamiaj starego instalatora; prześlij komunikat. Nie uruchamiaj Magisk ani nie zmieniaj kernela.

Po instalacji:
```bash
~/verus-android/ctl status
```
Oczekujemy v0.6, Autostart ON, reason OBSERVE_ONLY, armed false, good_samples 3, 0 wątków. Jeśli brak odczytów albo zbyt wysoka temperatura/błąd zasilania, nie uzbrajaj. Prześlij status. Termux:Boot otwórz raz; ustaw działanie bez ograniczeń baterii, sprawdź autostart Androida po restarcie jeszcze bez minera.

## 4. Rejestracja i panel
Instalator SSH wyświetli worker, login i odcisk klucza hosta. Sprawdź IP Wi-Fi (sieć farmy 192.168.0.0/24) na telefonie. Nadal pod USB, na PC:
```bash
bash register-v06.sh NR ADB_ID IP LOGIN
```
Podstaw wartości. Porównaj odcisk hosta pokazany w Termuxie z pytaniem SSH, dopiero potwierdź. Stary farm-access.sh rejestruje worker, nowy helper zapisuje serial dopiero po powodzeniu. Nie nadpisuje istniejącej rejestracji. Nie udostępniaj portów poza LAN, nie pomijaj kontroli klucza. Dotychczasowy farm-access.sh status/report/start/stop/restart i log pozostają podstawowym narzędziem; start uruchamia kontroler, nie uzbraja minera. Stop rozbraja i wyłącza autostart, restart też rozbraja. Wersja v0.6 wymaga świadomego uzbrojenia na telefonie. Dotychczasowy skrypt migracji/provision v0.4 nie obsługuje markera v0.6, nie używaj go do migracji tego urządzenia.

Panel v0.3 (w dotychczasowym katalogu panel-v0.2; nie nadpisuje zainstalowanego v0.1/v0.2; zamknij stary panel przed uruchomieniem):
```bash
cd panel-v0.2
bash uruchom.sh
```
Panel v0.3 akceptuje v0.4 + v0.6 oraz rozróżnia AP od CPU. Nie zmienia minera. Wersja v0.1 pokaże v0.6 jako nieobsługiwaną.

## 5. Pierwszy test (DOPIERO PO POTWIERDZENIU)
Domyślny limit 2, start 1. Przed testem potwierdź sprawną fizyczną baterię, właściwe chłodzenie i zasilanie, odczyt termiczny niezależnym pomiarem. Odczyt HAL to nie certyfikowane zabezpieczenie. Na telefonie:
```bash
~/verus-android/ctl arm
```
Wymaga świeżego statusu, 3 chłodnych próbek, wyraźnego TAK. Obserwuj na żywo; przy problemie natychmiast:
```bash
~/verus-android/ctl disarm
~/verus-android/ctl stop
```
Uzbrojenie jest ograniczone do pojedynczej instancji kontrolera; restart procesu lub Androida wraca do obserwacji. Disarm/stop usuwa marker. Nie pozostawiaj testowego telefonu bez nadzoru. Zmiana limitu wyłącznie po świadomym zatrzymaniu, np. ctl stop, ctl limit 1, ctl start (pozostaje rozbrojony). Nie zaczynaj od 8 wątków.

Progi eksperymentalne: CPU >=72°C redukcja wątków lub stop przy 1, >=75°C STOP; status termiczny >=2 STOP; wznowienie poniżej 68°C; BAT >=40°C redukcja, >=42°C STOP; wymagane obecne sprawne ogniwo, raportowane zewnętrzne zasilanie, co najmniej 30%, BAT >=10°C. Błędy czujników zatrzymują pracę; obydwa odczyty lokalne, max 4 s na każde zapytanie, interwał nominalnie 5 s; opóźnienie zatrzymania zależy od czasu odczytu i procesu (do kolejnych kilku sekund). Nie jest to sprzętowy bezpiecznik. Zabezpieczenie PDEATHSIG jak v0.4. Zachowano stopniowy ramp-up 120s i mechanizm czasowego cap po powtarzalnych timeoutach. Testy lokalne nie gwarantują prawidłowych wskazań czujników, rzeczywistej wydajności, stabilności autostartu, zasilania bez baterii ani startu telefonu po powrocie zasilania.

## 6. Audyt i integracja (29.12.2026)
Panel v0.3: wspólny monitoring v0.4 i v0.6, wersja per telefon, tryb obserwacji, zasilanie, procent baterii, CPU0/CPU1, progi uwagi właściwe dla każdej wersji. PC używa starego farm-access.sh i istniejącego rejestru. W trybie demo worker 11 jest fikcyjnym v0.6. 
Zmiana testowego kontrolera: zgoda na kopanie jest ważna tylko dla aktualnej instancji procesu. Stare (puste) markery nie uzbrajają nowego kontrolera. Ta zmiana jest tylko dla nowego telefonu i nie jest pakietem aktualizacji istniejących telefonów.
NIE instalować na działających workerach v0.4 ani telefonach bez ogniwa. Brak migracji v0.4 => v0.6, brak zweryfikowanego mapowania HAL na seryjnym Androidzie 11. Istniejące dwa skrypty boot zawierają wywołania start-services.sh; możliwość wyścigu runsvdir nadal wymaga testu po restarcie na docelowym urządzeniu. Nie przenosimy poprawki profilu z workera 1 w ciemno. Po restarcie sprawdzić jeden runsvdir, 0 wątków, armed false, SSH oraz świeże odczyty. 
Nie testowano realnego sprzętu w tym audycie. SHA256SUMS identyfikuje zawartość tej gałęzi, nie zastępuje niezależnego pomiaru temperatury ani weryfikacji instalatora Primo (upstream jest pobierany przy instalacji). Przy niestabilnych odczytach, uszkodzonym ogniwie lub przegrzewaniu nie uruchamiać minera.
