TERRA FARM PANEL v0.5
====================
Lokalny panel monitorowania Terra Android v0.4 oraz v0.6 dla Linuxa (CachyOS).
Wersja odczytowa; nie zmienia minera, autostartu, ADB, SSH ani ustawień
telefonu. Nie pobiera nic z Internetu. Przeglądarka korzysta wyłącznie
z lokalnego serwera na 127.0.0.1. Uruchamiaj jako zwykły użytkownik,
który już korzystał z farm-access.sh, bez sudo.

1. URUCHOMIENIE
---------------
Rozpakuj ZIP, wejdź do katalogu terra-farm-panel:
   bash uruchom.sh

Panel otworzy się w domyślnej przeglądarce pod adresem:
   http://127.0.0.1:8765/

Jeżeli przeglądarka nie otworzy się automatycznie, skopiuj ten adres
z terminala do Firefoksa/Chromium. Ctrl+C w terminalu zatrzymuje
TYLKO panel; nie zatrzymuje telefonów. W trakcie odczytu zamknięcie
może poczekać na zakończenie ograniczonych czasowo połączeń SSH.
Zamknięcie karty przeglądarki nie zatrzymuje serwera.

Zakładam, że dotychczasowy skrypt znajduje się:
   ~/farma-a20e/farm-access.sh
Jeśli jest gdzie indziej:
   bash uruchom.sh --script "$HOME/inny-katalog/farm-access.sh"
Wymagania: Python 3.10+ (biblioteka standardowa), bash, openssh,
istniejący farm-access.sh oraz działające rejestracje SSH.
Bez dodatkowych pakietów Pythona, bez sudo.

Uruchamiaj wersje v0.5 z tego katalogu; nie nadpisuj starszego panelu.

Tryb demonstracyjny (sztuczne dane, brak połączeń SSH):
   bash uruchom.sh --demo
W przypadku zajętego portu:
   bash uruchom.sh --port 0
Własny interwał (30–600 sekund po zakończeniu poprzedniego cyklu):
   bash uruchom.sh --interval 90

2. CO POKAZUJE
--------------
20 stanowisk zgodnie z fizyczną wieżą: dolne 01–07, środkowe 08–14,
górne 15–20. Zarejestrowane telefony są wykrywane w istniejącym
~/.config/verus-farm/targets przy każdym cyklu.
Odczyt co 60 s po zakończeniu cyklu; maksymalnie 5 równoległych
wywołań SSH (łącznie z raportami). Nie ma skanowania sieci.
Odświeżanie widoku przeglądarki co 2 s nie uruchamia dodatkowego SSH.

Karta pokazuje stan, temperaturę AP lub CPU oraz BAT, liczbę wątków i limit.
Kliknięcie: IP, autostart, REALBAT, thermal status, limit efektywny,
powód ograniczenia, czas usługi, starty i błędy czujników.
Wykres temperatury kontrolnej obejmuje do 60 ostatnich odczytów w trakcie tej sesji;
nie zachowujemy historii na dysku. Uwaga/Pracują przyciemnia
pozostałe stanowiska, żeby zachować ich fizyczne rozmieszczenie.

Brak SSH NIE oznacza, że telefon na pewno nie kopie. Stary stan
kontrolera, niespójny PID i niezgodność workera są odrębnie
rozpoznawane. Licznik aktywnych wątków opiera się wyłącznie na
potwierdzonych, świeżych raportach kontrolera; nie jest pomiarem poola.
Dla v0.4 AP >= 73°C, BAT >= 42°C; dla v0.6 CPU >= 72°C, BAT >= 40°C; thermal status >= 1 są progami WIZUALNEJ
UWAGI (nie dodatkowymi progami wyłączenia ani normą bezpieczeństwa).
Panel nie ingeruje w obowiązującą ochronę termiczną. BAT/REALBAT
w telefonie bez ogniwa może nie reprezentować jego temperatury.

Raport logów jest pobierany wyłącznie na żądanie, dla jednego
telefonu lub wszystkich. Zawiera średni/maksymalny hashrate,
okres logów, liczbę udziałów i czas w poszczególnych wątkach.
Średnie z różnych okresów NIE są bieżącym hashrate'em całej farmy.
Brak danych przedstawiamy jako „—”, nie jako zero.

3. BEZPIECZEŃSTWO I ZGODNOŚĆ
---------------------------
Używa wyłącznie istniejących odczytów:
   bash farm-access.sh status NR
   bash farm-access.sh report NR
Nie kopiuje kluczy SSH, nie modyfikuje known_hosts ani nie wyłącza
sprawdzania kluczy hosta. Dotychczasowy skrypt korzysta z klucza
zarejestrowanego w ~/.config/verus-farm, tak jak wcześniej (jego
normalne przygotowanie katalogów/uprawnień pozostaje bez zmian).
W razie błędu SSH uruchom dotychczasowy status z terminala i
rozwiąż błąd poza panelem. Nie ignoruj błędów klucza hosta.
Nie otwieraj / przekierowuj portu panelu na sieć lub Internet.
Panel nie ma własnego logowania i działa lokalnie jako użytkownik.

4. TESTY
---------
   python3 test_panel.py
Testy parserów, rejestru, błędów SSH, timeoutów, ochrony przed
niespójnymi raportami, integracji z fikcyjnym skryptem i HTTP.
Interfejs przygotowany dla współczesnych przeglądarek. Próba na
rzeczywistej farmie wymaga pierwszego uruchomienia na Twoim PC.
Nie testowano z fizycznymi telefonami ani z prawdziwymi kluczami SSH.

Wersja v0.4: CPU0/CPU1 w Android 13 prezentowane jako CPU, nie AP.
Tryb --demo zawiera v0.4 i v0.6 (worker 11 w obserwacji).

Panel v0.4 dodatkowo obsługuje dowolne zweryfikowane nazwy czujników CPU z profilu Android13-r2.

Panel v0.5: trwały autostart, rzeczywisty limit CPU6/7, blokada bezpieczeństwa i powody oczekiwania r5.
