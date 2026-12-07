# ACR122U am Windows-Rechner als Leser für den Kiosk

Nichts zu installieren: Das Programm nutzt PowerShell und den in Windows
eingebauten Kartenleser-Dienst (PC/SC).

## Einrichten
1. ACR122U per USB anstecken (Windows installiert den Treiber meist selbst).
2. **NFC Tools schließen**, sonst belegt es den Leser.
3. Ordner `leser-windows` auf den Rechner kopieren, `leser-starten.bat` doppelklicken.
   Adresse und Schlüssel stehen oben in der .bat-Datei.
4. Die Kiosk-Seite im Browser öffnen (`http://192.168.2.40:3050`) und anmelden
   (QR-Code oder Nummer). Die Seite muss offen bleiben, sie nimmt die Chips entgegen.
5. Chip auf den Leser legen: Piepton, der Pi wird ausgeliehen oder zurückgegeben.
   Zum nächsten Chip den alten erst wegnehmen.

## Optional: Leser-Schlüssel
Ohne Schlüssel kann jeder im Netz Codes an die Kiosk-Seite schicken. Setze in Portainer
(Edit stack settings → Environment variables) `READER_KEY=irgendeinGeheimnis` und trage
dasselbe in der .bat-Datei bei `set KEY=` ein.

## Fehlersuche
- "Kein Kartenleser gefunden": USB prüfen, NFC Tools schließen, Dienst "Smartcard" in Windows läuft?
- "kein Code erkannt": Der Chip enthält keinen Link mit `?scan=…`. Neu beschreiben.
- "keine Kiosk-Seite geöffnet": Seite im Browser öffnen, dann den Chip noch einmal auflegen.
- "Kiosk nicht erreichbar": Adresse/Port in der .bat prüfen.

## Karten ohne Link (z. B. Mifare Classic, 4-Byte-Nummer)
Lässt sich ein Chip nicht als NTAG lesen, sendet das Programm stattdessen die Chip-Nummer (UID),
z. B. `A43FE43D`. Trage diese Nummer in Snipe-IT beim Benutzer als *Mitarbeiternummer* ein,
dann meldet die Karte ihn am Kiosk an. Abschalten: `-UidFallback $false`.
