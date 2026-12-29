# Terra Android v0.6 – Android 13 Adaptive r2 (TEST)

Instalator dla **Samsung Galaxy A20e / SM-A202F, Android 13 (SDK 33), Termux ARM64**.
Nie wgrywa firmware, nie używa roota ani Magiska, nie zmienia SELinux, zabezpieczeń
termicznych, emulacji baterii ani ustawień ADB Wi-Fi. Nie migruje działających
workerów v0.4/v0.6. Wszystkie nowe instalacje zaczynają **od 0 wątków**.
Limit na czas testów 2 wątki, start 1. Te progi nie są certyfikacją bezpieczeństwa.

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
  na kopanie. Nie zmieniamy źródła podczas pracy. Utrata zasilania/danych rozbraja.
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
Do telefonu kopiuje wyłącznie publiczny klucz SSH i paczkę z sumami SHA256.

## 2. Telefon
Otwórz Termux:Boot raz, następnie Termux. Wykonaj `termux-setup-storage` i zezwól
na dostęp do plików. Wklej dokładnie komendę wydrukowaną przez prepare, np. dla
workera 12:
```bash
cd /sdcard/Download/terra-v06-12 && sha256sum -c SHA256SUMS && bash install-phone.sh
```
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
Na PC, po odczytaniu IP, loginu i odcisku hosta SSH z telefonu:
```bash
bash register-v06.sh NR ADB_ID IP LOGIN
bash panel-v0.2/uruchom.sh
```
Przed akceptacją porównaj odcisk hosta. Panel v0.4 (katalog panel-v0.2) obsługuje
v0.4, stare v0.6 oraz Android13-r2. Nie steruje pracą, używa istniejącego farm-access.sh.
Przed uruchomieniem nowego panelu zamknij stary.

## 4. Pierwszy test POD NADZOREM
Przed uzbrojeniem wykonaj restart Androida, sprawdź status, SSH, licznik runsvdir
(`adb -s ADB_ID shell 'ps -A | grep runsvdir'` — oczekujemy jednego nadzorcy Termuksa)
i sprawdź odczyty niezależnym termometrem w trakcie krótkiego kontrolowanego testu.
Nie pozostawiaj testowego telefonu bez nadzoru. Jeżeli odczyty nie reagują na zmianę
obciążenia, występują błędy lub przegrzewanie, przerwij.
```bash
~/verus-android/ctl arm
```
Wyłącznie po świadomym TAK i 3 poprawnych chłodnych próbkach. Po restarcie procesu/
telefonu i po utracie kluczowych odczytów lub zasilania trzeba ponownie uzbroić.
Ochrona CPU: redukcja przy 72°C, STOP przy 75°C lub statusie >=2; BAT redukcja przy
40°C, STOP przy 42°C; wymagane raportowane zewnętrzne zasilanie, poprawna bateria,
min. 30%, BAT >=10°C. Interwał nominalnie 5 s; odczyty maks. 4 s każdy. Program nie
zastępuje sprzętowego zabezpieczenia. Bateria uszkodzona lub spuchnięta => nie uruchamiaj.
Natychmiastowe polecenia zatrzymania:
```bash
~/verus-android/ctl disarm
~/verus-android/ctl stop
```
Migracji istniejącego v0.4/v0.6, profili bez baterii oraz automatycznego startu
kopania po restarcie nie wdrażamy bez odrębnej weryfikacji. Nie usuwaj istniejących
danych, aby wymusić instalację.
