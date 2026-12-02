// SPDX-License-Identifier: GPL-2.0-only
//
// Language of the project page (index.html) and the installer (install.html),
// as in the device's web interface: English is the source and the fallback;
// the markup's texts are read from the page itself (data-i18n: the element's
// HTML; data-i18n-aria, -title, -alt: that attribute), the installer's own
// texts are in STRINGS.en. German has an entry for each. The language was
// chosen before the first paint (the stored choice, else the browser's); the
// EN/DE switch changes it at once and keeps it. Without JavaScript the pages
// stay English. Loaded as a classic script at the end of the body, so the
// markup is translated before the first paint and before installer.js runs.

(function () {
  "use strict";

  const STRINGS = {
    en: {
      "theme": "Theme: {0}", "theme.auto": "auto", "theme.light": "light", "theme.dark": "dark",

      "ins.whatBoot": "an Android boot image", "ins.whatExt4": "a raw ext4 image",
      "ins.available": "Available", "ins.missing": "Missing", "ins.yes": "Yes", "ins.no": "No",
      "ins.needSecure": "Open this page over https, or from http://localhost/ when you run it yourself.",
      "ins.noUsb": "This browser has no WebUSB. Use Chrome, Edge, Brave or Opera on a desktop computer, or follow the install guide (docs/install.md) with the fastboot command-line tool instead.",
      "ins.checking": "Checking…", "ins.wrongFile": "Wrong file",
      "ins.wrongFileMeta": "{0} is not {1}. Expected {2}.",
      "ins.mismatch": "Checksum mismatch", "ins.verified": "Verified", "ins.notVerified": "Not verified",
      "ins.sumsBad": "{0}: does not match {1}. The file is damaged or a different one, and will not be flashed",
      "ins.sumsOk": "{0}, matches {1}", "ins.relOk": "{0}, matches release {1}",
      "ins.relBad": "{0}: does not match release {1}. The download is damaged and will not be flashed. Try again",
      "ins.relOther": ": not the file of release {0} (built yourself, or another version)",
      "ins.release": "release {0}", "ins.sumsFrom": "the checksum file {0}",
      "ins.progress": "{0}: {1}", "ins.progressOf": "{0}: {1} of {2}",
      "ins.dlFailed": "Download failed ({0}). Try again, or get the files from All releases and pick them below.",
      "ins.allReleases": "All releases", "ins.whyNone": "no release published yet",
      "ins.whyLimit": "GitHub's request limit for this network is used up until {0}", "ins.whyStatus": "GitHub answered {0}",
      "ins.whyOffline": "no connection to GitHub", "ins.whyAsset": "{0} has no usable {1}",
      "ins.dlAsset": "Download {0} ({1})", "ins.notFound": "Not found", "ins.unavailable": "Unavailable",
      "ins.noRelease": "Could not get the latest release ({0}). Get the images from the releases page, or build them, then pick them below.",
      "ins.getTag": "Download and use {0}",
      "ins.pickBelow": "Download both images, then pick them below. They are checked against the release before anything is flashed.",
      "ins.noSums": "GitHub gave no checksums: compare the SHA-256 shown below with the release's SHA256SUMS yourself.",
      "ins.published": "Published {0}. ", "ins.older": "Older versions and release notes: ",
      "ins.noShaLines": "{0} has no SHA-256 lines.", "ins.sumsLoaded": "{0} loaded: the images are checked against it.",
      "ins.matches": "matches {0}", "ins.notVerifiedLong": "checksum not verified", "ins.describe": "{0} ({1}, {2}) → {3}",
      "ins.noImage": "No image yet: go back to Images and pick {0}.",
      "ins.refusePart": "Refusing to write partition {0}.", "ins.size4096": "The image size is not a multiple of 4096 bytes.",
      "ins.sparse": "This is already a sparse image; pick the raw image instead.",
      "ins.sending": "Sending", "ins.writing": "Writing", "ins.sendingPiece": "Sending piece {0} of {1}",
      "ins.writingPiece": "Writing piece {0} of {1}",
      "ins.refused": "The bootloader refused: {0}.", "ins.noReason": "no reason given",
      "ins.timeout": "No answer from the device. Unplug power, start fastboot again and reconnect.",
      "ins.denied": "Access denied. Close other programs using the Echo, such as fastboot. Windows needs the WinUSB driver, Linux a udev rule (step 1).",
      "ins.noDevice": "No device chosen. An empty list means the Echo is not in fastboot or not seen: check the USB, hold Action (U-Boot step) or Volume Up (System step) while plugging in power, and on Windows check the driver (step 1).",
      "ins.lost": "The USB connection was lost.",
      "ins.confirmTitle": "Flash {0}?", "ins.kvPartition": "Partition", "ins.kvImage": "Image", "ins.kvSize": "Size",
      "ins.kvChecksum": "Checksum",
      "ins.p1found": "Kaeru fastboot",
      "ins.p1wrong": "This is U-Boot's fastboot: U-Boot is already on boot_a. Skip this phase (below). For Kaeru's fastboot, unplug power, hold Action and plug in again.",
      "ins.p1warn": "This replaces boot_a. Keep your boot_a dump: it is your way back.",
      "ins.p1recover": "Nothing is lost: Kaeru's fastboot does not depend on boot_a. Unplug power, hold Action, plug in and try again. If the bootloader refuses, the Echo may not be unlocked with Kaeru.",
      "ins.p1done": "U-Boot is on boot_a and the Echo is rebooting. Continue with the System step.",
      "ins.p2found": "U-Boot fastboot",
      "ins.p2wrong": "This is Kaeru's fastboot, not U-Boot's. Either Action was held, or U-Boot is not on boot_a yet (do the U-Boot step first). Unplug power, hold Volume Up (+) and plug in again.",
      "ins.p2warn": "This erases {0} and makes it the slot lidar boots from.",
      "ins.p2recover": "U-Boot's fastboot is still there: unplug power, hold Volume Up (+), plug in and flash again. With an incomplete system, U-Boot opens fastboot by itself. Kaeru's fastboot (Action) also stays available.",
      "ins.p2done": "The system is installed and the Echo is rebooting into lidar.",
      "ins.noPart": "This U-Boot has no {0} partition.", "ins.tooBig": "The image ({0}) is larger than {1} ({2}).",
      "ins.refuseSlot": "Refusing slot {0}.", "ins.selectSlot": "Selecting slot {0}", "ins.rebooting": "Rebooting",
      "ins.flashing": "Flashing…", "ins.unknown": "Unknown device", "ins.wrongMode": "Wrong mode", "ins.cannot": "Cannot flash",
      "ins.connected": "{0} connected", "ins.notConnected": "Not connected", "ins.done": "Done", "ins.disconnected": "Disconnected",
      "ins.st.done": "done", "ins.st.skipped": "skipped", "ins.imgCount": "{0} of {1} images",
      "ins.connectFirst": "Connect to {0} first.",
      "ins.pickDl": "Pick the downloaded files", "ins.pickFiles": "Pick the image files",
      "ins.unknownMsg": "Unknown fastboot device: neither Kaeru on an Echo Plus 2nd gen nor lidar's U-Boot. Nothing was written. Unplug other fastboot devices and try again.",
      "ins.nothing": "{0} Nothing was written.", "ins.failed": "Failed: {0}\n{1}", "ins.pct": "{0}, {1} %", "ins.doneProg": "Done",
      "ins.fileProto": "Open this page over https or from a local web server (for example \"python -m http.server\" in this folder, then http://localhost:8000/install.html). It cannot run from a file.",
    },

    de: {
      "theme": "Design: {0}", "theme.auto": "System", "theme.light": "Hell", "theme.dark": "Dunkel",
      "com.language": "Sprache", "nav.menu": "Menü", "nav.newTab": "(öffnet in neuem Tab)",

      /* shared: top bar and footer */
      "nav.sections": "Abschnitte", "nav.project": "Projekt", "nav.features": "Funktionen", "nav.interface": "Oberfläche",
      "nav.voice": "Sprachsteuerung", "nav.install": "Installation", "nav.faq": "FAQ",
      "nav.source": "Quellcode auf GitHub", "nav.top": "lidar-mainline, zum Seitenanfang",
      "nav.projectPage": "lidar-mainline, Projektseite (öffnet in neuem Tab)", "foot.installer": "Installer", "foot.source": "Quellcode",
      "foot.releases": "Releases", "foot.licence": "Lizenz", "foot.projectPage": "Projektseite",

      /* project page */
      "lp.title": "lidar-mainline: offene Firmware für den Echo Plus (2. Gen.)",
      "lp.skip": "Zum Inhalt springen",
      "lp.tag": "Frühe Testversion",
      "lp.h1": "Dein Echo Plus <span class=\"grad\">mit offener Firmware.</span>",
      "lp.pitch": "lidar-mainline ersetzt Fire OS auf dem Amazon Echo Plus (2. Generation) durch Mainline-Linux und U-Boot. Daraus wird ein Bluetooth-Lautsprecher mit eigener Klangregelung, einem Lichtring, der zur Musik leuchtet, einem experimentellen Sprachassistenten, der direkt auf dem Gerät zuhört und antwortet, und einer Weboberfläche, die der Lautsprecher selbst bereitstellt.",
      "lp.ctaInstall": "Im Browser installieren", "lp.ctaSource": "Quellcode auf GitHub",
      "lp.heroNeeds": "Voraussetzung ist ein bereits entsperrter Echo Plus (2. Gen.), den du über die Testkontakte an der Unterseite per USB anschließt. <a href=\"#install\">Was du brauchst</a>",
      "lp.glance": "Auf einen Blick", "lp.fact1": "<b>Mainline</b>-Linux und U-Boot", "lp.fact2": "<b>Sprachsteuerung</b> auf dem Gerät",
      "lp.fact3": "<b>Bluetooth</b>-Lautsprecher", "lp.fact4": "<b>Open</b> Source",
      "lp.echoTitle": "Ein Echo Plus (2. Generation) von oben: vier Tasten, sieben Mikrofonöffnungen und am Rand der cyanfarben leuchtende Lichtring",
      "lp.chip1": "„Hey Jarvis“ direkt auf dem Gerät", "lp.chip2": "Bluetooth mit AAC und SBC", "lp.chip3": "7-Band-Spektrum im Lichtring",
      "lp.featEyebrow": "Was er kann", "lp.featTitle": "Ein Lautsprecher ohne Blackbox",
      "lp.featSub": "Alles läuft auf dem Echo: kein Konto, keine App, kein Cloud-Dienst dazwischen.",
      "lp.speaker": "Lautsprecher",
      "lp.speakerText": "Bluetooth-Lautsprecher mit AAC und SBC. Zum Koppeln hältst du die Aktionstaste gedrückt, Signaltöne geben Rückmeldung. Bass, Mitten, Höhen und eine Lautstärkeanhebung regelst du selbst, zusätzlich zur Klangabstimmung ab Werk. Lautstärke- und Stummtaste funktionieren wie gewohnt.",
      "lp.ring": "Lichtring",
      "lp.ringText": "Zeigt die Lautstärke als Bogen, leuchtet rot, wenn die Mikrofone stummgeschaltet sind, und bewegt sich zur Musik: als Pegel oder 7-Band-Spektrum. Ein Lichtsensor passt die Helligkeit an den Raum an.",
      "lp.voice": "Sprachsteuerung", "lp.experimental": "Experimentell",
      "lp.voiceText": "Weckwort „Hey Jarvis“, sieben Mikrofone mit Echounterdrückung und Beamforming, Spracherkennung direkt auf dem Echo und Antworten mit lokalen Piper-Stimmen. Timer, Wecker, Lautstärke und Musik erledigt der eingebaute Assistent; alles andere beantwortet Claude, wenn du deinen eigenen API-Schlüssel einträgst.",
      "lp.webui": "Weboberfläche",
      "lp.webuiText": "Läuft auf dem Echo selbst: Übersicht, Musikbibliothek, Klang, Sprachsteuerung, Lichtring, WLAN, Bluetooth und Sicherheit. Hell oder dunkel, auf Deutsch oder Englisch, auch fürs Handy – und auf Wunsch mit PIN oder Passwort geschützt.",
      "lp.privacy": "Datenschutz",
      "lp.privacyText": "Die Stummtaste schaltet die Mikrofone weiterhin per Hardware ab. Keine Aufnahme verlässt den Echo, denn Weckwort und Spracherkennung laufen auf dem Gerät. Mit einem API-Schlüssel für Claude geht nur der Text der Fragen hinaus, die der Assistent nicht selbst beantworten kann.",
      "lp.open": "Open Source",
      "lp.openText": "Mainline-Linux, U-Boot und die Werkzeuge, die darauf aufbauen, größtenteils unter GPL-2.0 (siehe <a href=\"https://github.com/LeagueRaINi/lidar-mainline/blob/main/LICENSING.md\">Lizenzen</a>). Die Images kannst du selbst bauen; mit selbst gebauten Images betreibt der Echo auch seinen Zigbee- und Thread-Funk für Home Assistant.",
      "lp.uiEyebrow": "Weboberfläche", "lp.uiTitle": "Direkt vom Lautsprecher",
      "lp.uiSub": "Du öffnest den Echo in jedem Browser in deinem Netzwerk, ganz ohne App. Die Bilder sind Screenshots vom echten Gerät.",
      "lp.tabOverview": "Übersicht", "lp.tabVoice": "Sprachsteuerung", "lp.tabSound": "Klang", "lp.tabRing": "Lichtring",
      "lp.tabMusic": "Musik", "lp.tabWifi": "WLAN", "lp.tabSecurity": "Sicherheit",
      "lp.altOverview": "Übersicht: Lautstärke, laufende Wiedergabe und Kacheln für Mikrofone, Sprachassistent, nächsten Timer oder Wecker, WLAN, Bluetooth und Klangabstimmung",
      "lp.altVoice": "Sprachsteuerung: Schalter für Assistent und Mikrofone, Weckwort, Empfindlichkeit, Sprache und eine Live-Anzeige, aus welcher Richtung die Mikrofone hören",
      "lp.altSound": "Klang: Lautstärke, maximale Lautstärke, Klangregelung für Bass, Mitten und Höhen, Lautstärkeanhebung und Status der Klangabstimmung",
      "lp.altRing": "Lichtring: Art der Klanganzeige, Dimmen im Dunkeln, Helligkeit und Lautstärkebogen",
      "lp.altMusic": "Musik: Player und Bibliothek; neue Titel ziehst du als Audiodateien auf die Seite",
      "lp.altBluetooth": "Bluetooth: Funkstatus, gekoppelte Handys, Kopplungsmodus, Lautsprechername, Dauer des Kopplungsmodus und Signaltöne",
      "lp.altWifi": "WLAN: verbundenes Netzwerk mit Signal und Frequenzband, Netzwerksuche und Land",
      "lp.altSecurity": "Sicherheit: Anmeldung mit PIN oder Passwort (optional) und die Netzwerke, über die die Weboberfläche erreichbar ist",
      "lp.capOverview": "Der Lautsprecher auf einen Blick: Lautstärke, Wiedergabe, Mikrofone, Assistent, nächster Timer und Verbindungen.",
      "lp.capVoice": "Weckwort, Empfindlichkeit und Sprache, dazu der Beamformer live: Der leuchtende Balken zeigt, in welche Richtung der Echo gerade hört.",
      "lp.capSound": "Klangregelung für Bass, Mitten und Höhen plus Lautstärkeanhebung, zusätzlich zur Klangabstimmung ab Werk.",
      "lp.capRing": "Lautstärkebogen, Stummschaltung, Pegel oder 7-Band-Spektrum zur Musik – und wie stark der Ring im Dunkeln dimmt.",
      "lp.capMusic": "Audiodateien auf die Seite ziehen – der Echo spielt sie ab.",
      "lp.capBluetooth": "Kopplungsmodus, gekoppelte Handys, der Name, unter dem Handys den Echo finden, und die Signaltöne beim Koppeln.",
      "lp.capWifi": "Das WLAN des Echo mit Signal, Frequenzband und Datenrate.",
      "lp.capSecurity": "Auf Wunsch PIN oder Passwort für die ganze Oberfläche – und von wo aus sie erreichbar ist.",
      "lp.phonesTitle": "Passt in eine Hand",
      "lp.phonesText": "Auf dem Handy dieselbe Oberfläche, mit der Navigation am unteren Rand. Hell oder dunkel, wie im System eingestellt.",
      "lp.tick1": "Keine App, nur ein Browser", "lp.tick2": "Auf Wunsch mit PIN oder Passwort",
      "lp.tick3": "Geführte Einrichtung beim ersten Start",
      "lp.altPhoneOverview": "Übersicht auf dem Handy", "lp.altPhoneVoice": "Sprachsteuerung auf dem Handy",
      "lp.voiceEyebrow": "Sprachsteuerung", "lp.voiceTitle": "Vom Weckwort bis zur Antwort – alles auf dem Echo",
      "lp.voiceSub": "Die Sprachverarbeitung läuft auf dem Lautsprecher. Nur Fragen, die der Assistent nicht selbst beantworten kann, gehen nach außen – und auch das nur, wenn du es einrichtest.",
      "lp.flow1": "Weckwort", "lp.flow1Text": "Der Echo erkennt „Hey Jarvis“ selbst. Wie empfindlich, stellst du ein.",
      "lp.flow2": "Richtung", "lp.flow2Text": "Sieben Mikrofone mit Echounterdrückung und Beamforming. Der Ring leuchtet in Richtung der Person, die spricht.",
      "lp.flow3": "Erkennung", "lp.flow3Text": "Der Echo macht aus Sprache selbst Text, auf Deutsch oder Englisch. Das Sprachmodell lädt er einmal herunter.",
      "lp.flow4": "Assistent",
      "lp.flow4Text": "Timer, Wecker, Lautstärke, Musik, Uhrzeit und Datum erledigt der Assistent selbst und antwortet mit einer lokalen Stimme. Alles andere kann er an Claude weitergeben, wenn du deinen eigenen API-Schlüssel einträgst.",
      "lp.altBeam": "Die Karte „Zuhören“ der Weboberfläche: zwölf Kacheln rund um den Echo. Die Kacheln zur Aktionstaste hin zeigen eine Stimme, dort leuchtet auch der Lichtring. Das Weckwort wurde 13-mal erkannt.",
      "lp.beamCap": "Der Beamformer live in der Weboberfläche.",
      "lp.privTitle": "Datenschutz von Grund auf – in Hardware und Software",
      "lp.priv1": "Die Stummtaste schaltet die Mikrofone per Hardware ab, der Ring leuchtet dann rot.",
      "lp.priv2": "Keine Aufnahme verlässt den Echo: Weckwort, Spracherkennung und Sprachausgabe laufen auf dem Gerät.",
      "lp.priv3": "Nur mit API-Schlüssel für Claude geht etwas hinaus: der Text von Fragen, die der eingebaute Assistent nicht beantworten kann.",
      "lp.routeEcho": "Auf dem Echo", "lp.routeWake": "Weckwort", "lp.routeStt": "Erkennung", "lp.routeAssistant": "Assistent",
      "lp.routeVoice": "Sprachausgabe", "lp.routeWire": "nur offene Fragen – mit deinem Schlüssel", "lp.routeOpt": "optional",
      "lp.online": "<b>Ins Internet nur, wenn nötig:</b> für die Uhrzeit (NTP), um einmal das Sprachmodell für deine Sprache zu laden, und für Claude, falls du einen Schlüssel einträgst.",
      "lp.instEyebrow": "Installation", "lp.instTitle": "Direkt aus dem Browser flashen",
      "lp.instSub": "Der Installer ist eine Webseite, die per USB (WebUSB) direkt mit dem Echo spricht. Er überschreibt zwei Partitionen und sonst nichts.",
      "lp.step1": "Entsperren und sichern",
      "lp.step1Text": "Der Echo muss bereits entsperrt sein (Kaeru-Fastboot), und du brauchst deine eigene Sicherung von <code>boot_a</code>. Diese Seite entsperrt nichts und enthält keine Exploits; welche Voraussetzungen gelten, steht in der <a href=\"https://github.com/LeagueRaINi/lidar-mainline/blob/main/docs/install.md#prerequisites\">Installationsanleitung</a>.",
      "lp.step2": "USB anschließen", "lp.step2Text": "Du schließt USB über Pogo-Pins an die Testkontakte auf der Unterseite an. Wo sie liegen, zeigt der Installer mit Fotos.",
      "lp.step3": "Installer öffnen", "lp.step3Text": "In Chrome, Edge, Brave oder Opera am Computer. Ein Klick lädt die neueste Version herunter und prüft sie.",
      "lp.step4": "Flashen und starten", "lp.step4Text": "Erst U-Boot, dann das System. Der Echo startet lidar, und seine Weboberfläche führt dich durch die Einrichtung.",
      "lp.altJig": "Die Unterseite des Echo mit einem Pogo-Pin-Adapter auf den Testkontakten",
      "lp.need": "Das brauchst du", "lp.need1": "Einen Echo Plus (2. Gen.), bereits entsperrt", "lp.need2": "Eine eigene Sicherung von <code>boot_a</code>",
      "lp.need3": "USB über Pogo-Pins an den Testkontakten", "lp.need4": "Einen Chromium-Browser am Computer",
      "lp.openInstaller": "Installer öffnen",
      "lp.faqEyebrow": "Stand und Fragen", "lp.faqTitle": "Bevor du flashst",
      "lp.q1": "Wie ausgereift ist das Projekt?",
      "lp.a1": "Bisher gibt es nur frühe Testversionen, und von Version zu Version ändert sich noch einiges. Die Sprachsteuerung ist experimentell, der Installer neu. Lies vor dem Start den <a href=\"https://github.com/LeagueRaINi/lidar-mainline/blob/main/docs/status.md\">aktuellen Stand</a>.",
      "lp.q2": "Ist das sicher?",
      "lp.a2": "Der Installer überschreibt nur zwei Partitionen, eine für U-Boot und eine für das System, und fragt vor jeder nach. Mit deiner eigenen Sicherung kannst du Fire OS wiederherstellen. Trotzdem gilt: dein Gerät, dein Risiko – eine Garantie gibt es nicht.",
      "lp.q3": "Kann ich zu Fire OS zurück?",
      "lp.a3": "Ja. Halte beim Einstecken des Netzteils die Aktionstaste gedrückt, dann startet Kaeru-Fastboot. Darüber flashst du deine Sicherung von <code>boot_a</code> zurück; die Befehle stehen in der <a href=\"https://github.com/LeagueRaINi/lidar-mainline/blob/main/docs/install.md#installing\">Installationsanleitung</a>.",
      "lp.q4": "Welche Browser funktionieren?",
      "lp.a4": "Chrome, Edge, Brave und Opera am Computer, denn sie unterstützen WebUSB. Mit Firefox oder Safari geht es nicht; dann installierst du nach der <a href=\"https://github.com/LeagueRaINi/lidar-mainline/blob/main/docs/install.md#installing\">Installationsanleitung</a> mit dem Kommandozeilenwerkzeug <code>fastboot</code>.",
      "lp.q5": "Brauche ich ein Konto oder einen Cloud-Dienst?",
      "lp.a5": "Ein Konto brauchst du nicht. Ins Internet geht der Echo nur für die Uhrzeit (NTP), um einmal das Sprachmodell zu laden, und für Claude, falls du deinen eigenen API-Schlüssel einträgst.",
      "lp.q6": "Was ist mit Zigbee und Thread?",
      "lp.a6": "Mit selbst gebauten Images betreibt der Echo auch seinen Zigbee- und Thread-Funk für Home Assistant. In den veröffentlichten Images fehlt dieser Teil, weil er Software von Silicon Labs braucht, die nicht mit den Releases verteilt werden darf.",
      "lp.final": "Alles vorbereitet? Dann kann’s losgehen.",
      "lp.footText": "Offene Firmware für den Echo Plus (2. Gen.). Größtenteils unter GPL-2.0, siehe <a href=\"https://github.com/LeagueRaINi/lidar-mainline/blob/main/LICENSING.md\">Lizenzen</a>.",
      "lp.legal": "Unabhängiges Projekt; es steht in keiner Verbindung zu Amazon und wird von Amazon weder unterstützt noch gesponsert. Echo und zugehörige Marken sind Marken von Amazon.com, Inc. oder verbundenen Unternehmen. Claude ist ein Produkt von Anthropic; auch Anthropic steht in keiner Verbindung zu diesem Projekt. Ohne Gewähr: Du flashst dein Gerät auf eigenes Risiko.",

      /* installer */
      "ins.title": "Installer · lidar-mainline", "ins.skip": "Zum Installer springen",
      "ins.early": "Frühe Testversion", "ins.h1": "lidar im Browser installieren", "ins.how": "So funktioniert’s",
      "ins.fact1": "Per USB, direkt von dieser Seite aus (WebUSB)", "ins.fact2": "Die Images bleiben auf deinem Computer, hochgeladen wird nichts",
      "ins.fact3": "Überschreibt nur <code>boot_a</code> und <code>system_b</code>",
      "ins.progressTitle": "Fortschritt", "ins.railTitle": "Echo Plus 2. Gen.", "ins.railSub": "Sechs Schritte, zweimal flashen",
      "ins.steps": "Schritte", "ins.s2": "Vorbereitung", "ins.s6": "Fertig",
      "ins.railHelp": "Du kommst nicht weiter oder hast kein WebUSB? Die <a href=\"https://github.com/LeagueRaINi/lidar-mainline/blob/main/docs/install.md#installing\" target=\"_blank\" rel=\"noopener\">Installationsanleitung</a> beschreibt die Installation von Hand mit <code>fastboot</code>.",
      "ins.step1of6": "Schritt 1 von 6", "ins.step2of6": "Schritt 2 von 6", "ins.step3of6": "Schritt 3 von 6",
      "ins.step4of6": "Schritt 4 von 6 · Phase 1", "ins.step5of6": "Schritt 5 von 6 · Phase 2", "ins.step6of6": "Schritt 6 von 6",
      "ins.browserCheck": "Browser prüfen", "ins.browserLead": "Diese Seite verbindet sich per USB direkt mit dem Echo. Hochgeladen wird nichts.",
      "ins.webusbMeta": "Chrome, Edge, Brave oder Opera am Computer, nicht Firefox oder Safari.",
      "ins.secure": "Sichere Verbindung", "ins.secureMeta": "WebUSB funktioniert nur über https oder localhost.",
      "ins.winSum": "Windows: WinUSB-Treiber",
      "ins.win1": "Der Browser erreicht den Echo nur über den Treiber <b>WinUSB</b>. Wenn <code>fastboot</code> an diesem PC schon mit dem Echo funktioniert, ist der Treiber bereits installiert. Beide Phasen nutzen dieselbe USB-ID, ein Treiber genügt also.",
      "ins.win2": "Wenn der Echo in der Geräteliste des Browsers fehlt oder „Zugriff verweigert“ erscheint:",
      "ins.winA": "Starte Kaeru-Fastboot: Halte die <b>Aktionstaste</b> gedrückt und steck das Netzteil ein. Im Geräte-Manager erscheint der Echo als <i>Android Bootloader Interface</i>, <i>Android ADB Interface</i> oder als unbekanntes Gerät mit der USB-ID <code>0BB4:0C01</code>.",
      "ins.winB": "Installiere den Treiber auf einem der beiden Wege:\n            <ul class=\"plain\">\n              <li><a href=\"https://zadig.akeo.ie/\" target=\"_blank\" rel=\"noopener\">Zadig</a>: <code>0BB4 0C01</code> und <b>WinUSB</b> auswählen, dann auf „Install Driver“ klicken.</li>\n              <li><a href=\"https://developer.android.com/studio/run/win-usb\" target=\"_blank\" rel=\"noopener\">Google USB Driver</a>: Treiber aktualisieren → Auf meinem Computer nach Treibern suchen → Aus einer Liste verfügbarer Treiber auf meinem Computer auswählen → Datenträger → <code>android_winusb.inf</code> → <i>Android Bootloader Interface</i>.</li>\n            </ul>",
      "ins.winC": "Steck das USB-Kabel neu ein und beende andere Programme, die auf den Echo zugreifen, etwa <code>fastboot</code>.",
      "ins.linuxSum": "Linux: USB-Berechtigungen",
      "ins.linux1": "Bei „Zugriff verweigert“ speicherst du diese udev-Regel als <code>/etc/udev/rules.d/51-fastboot.rules</code>:",
      "ins.linux2": "Führe danach <code>sudo udevadm control --reload</code> aus und steck das USB-Kabel neu ein.",
      "ins.next": "Weiter", "ins.back": "Zurück",
      "ins.beforeLead": "Was du brauchst und was sich am Echo ändert.", "ins.needTitle": "Das brauchst du",
      "ins.need1": "Einen Echo Plus 2. Gen., <b>bereits mit Kaeru-Fastboot entsperrt</b> (beim Einstecken des Netzteils die <b>Aktionstaste</b> gedrückt halten). Diese Seite entsperrt nichts; wie das geht, steht unter <a id=\"link-prereq\" target=\"_blank\" rel=\"noopener\">Voraussetzungen</a>.",
      "ins.need2": "Deine eigene Sicherung von <code>boot_a</code>, die beim Entsperren entstanden ist. Mit ihr kommst du zu Fire OS zurück.",
      "ins.need3": "Eine USB-Verbindung zu den Kontakten auf der Unterseite (D+, D−, GND), zum Beispiel über den Pogo-Pin-Adapter des Projekts.",
      "ins.need4": "Die beiden Images (nächster Schritt).",
      "ins.altPads": "Die Unterseite des Echo, Etikettenschrift aufrecht, rechts daneben das Fenster mit sechs goldenen Kontakten. Obere Reihe von links nach rechts: TM45, D+, D−. Untere Reihe: TM35, GND und unten rechts 17 V",
      "ins.padsCap": "Die Kontakte auf der Unterseite; die Etikettenschrift steht aufrecht.",
      "ins.thContact": "Kontakt", "ins.thSignal": "Signal", "ins.thConnect": "Anschließen?",
      "ins.pad1": "oben Mitte (TM4)", "ins.pad2": "oben rechts (TM5)", "ins.pad3": "unten Mitte (TM37)", "ins.pad4": "unten rechts (TM33)",
      "ins.pad5": "oben links (TM45)", "ins.pad6": "unten links (TM35)", "ins.ground": "Masse", "ins.hot": "etwa 17 V vom Netzteil",
      "ins.usbId": "USB-ID", "ins.unknownPad": "unbekannt, vermutlich USB-Versorgung für die Fertigung",
      "ins.padYes": "ja", "ins.padNo": "nein", "ins.padNever": "<b>niemals</b>",
      "ins.altJig": "Der Pogo-Pin-Adapter, an die Unterseite des Echo geklemmt; sein Kabel führt nach rechts weg",
      "ins.jigCap": "Der Pogo-Pin-Adapter (<code>pogo-jig/</code>): Nur D+, D− und GND sind verdrahtet.",
      "ins.hotCallout": "<b>Der Kontakt unten rechts führt etwa 17 V.</b> Niemals anschließen oder überbrücken.",
      "ins.written": "Was überschrieben wird",
      "ins.bootMeta": "Enthält bisher den Kernel von Fire OS, danach U-Boot, das lidar startet.",
      "ins.systemMeta": "Reserve-Slot für Fire-OS-Updates. Sein Inhalt wird gelöscht.",
      "ins.noFireos": "<b>Danach startet Fire OS nicht mehr.</b> Sein System auf <code>system_a</code> bleibt aber unverändert (lidar liest daraus WLAN-Firmware und Klangabstimmung). Flashst du deine Sicherung von <code>boot_a</code> über Kaeru-Fastboot zurück, startet Fire OS wieder.",
      "ins.nothingElse": "Andere Partitionen rührt der Installer nicht an, und Kaeru-Fastboot bleibt für die Wiederherstellung erhalten. Spätere Versionen werden auch <code>system_a</code> für Updates nutzen: Sie fragen vorher und bieten an, ein vollständiges Fire-OS-Image zu sichern. Ohne diese Sicherung gibt es dann keinen Weg zurück.",
      "ins.slotWarn": "<b>Brich hier ab, wenn dein Fire OS von <code>system_b</code> läuft:</b> Der Installer würde es löschen. Normalerweise läuft Fire OS von <code>system_a</code>; über Fastboot kann der Installer aber nicht erkennen, welcher Slot aktiv ist. Prüfen kannst du das an der seriellen Konsole an TM58 (1,8 V, 921600 Baud), während Fire OS startet: Die Kernel-Kommandozeile enthält <code>androidboot.slot_suffix=_a</code> oder <code>_b</code>. Bei <code>_b</code> installierst du von Hand mit <code>system_a</code>, wie in der <a href=\"https://github.com/LeagueRaINi/lidar-mainline/blob/main/docs/install.md#installing\" target=\"_blank\" rel=\"noopener\">Installationsanleitung</a> beschrieben.",
      "ins.accept": "Mein Echo ist mit Kaeru-Fastboot entsperrt, und ich habe eine eigene Sicherung von <code>boot_a</code>. Mir ist klar, dass <code>system_b</code> gelöscht wird und Fire OS erst wieder startet, wenn ich die Sicherung zurückspiele. Ich handle auf eigenes Risiko.",
      "ins.imagesLead": "Lade die beiden Images der neuesten Version herunter. Sie bleiben auf diesem Computer.",
      "ins.latest": "Neueste Version", "ins.looking": "Suche läuft…", "ins.asking": "Neueste Version wird bei GitHub abgefragt…",
      "ins.get": "Herunterladen und verwenden", "ins.getSub": "Beide Images, per Prüfsumme kontrolliert",
      "ins.pick": "Oder vorhandene Dateien auswählen", "ins.own": "Selbst gebaute Images", "ins.choose": "Datei wählen",
      "ins.dlLabel": "Download", "ins.p1progLabel": "U-Boot wird geflasht", "ins.p2progLabel": "System wird geflasht",
      "ins.ownText": "Eigene Builds (in <code>out/</code>) gelten als „nicht geprüft“. Damit sie geprüft werden, legst du in <code>out/</code> eine Prüfsummendatei an und wählst sie hier aus:",
      "ins.ubootLead": "<code>lidar-uboot.img</code> kommt über Kaeru-Fastboot auf <code>boot_a</code>.",
      "ins.startKaeru": "Kaeru-Fastboot starten", "ins.unplug": "Zieh das Netzteil ab; das USB-Kabel bleibt eingesteckt.",
      "ins.holdAction": "Halte die <b>Aktionstaste</b> (mit dem Punkt) gedrückt und steck das Netzteil ein. Lass die Taste erst nach ein paar Sekunden los.",
      "ins.pressConnect": "Klicke auf „Verbinden“ und wähle das Gerät aus.",
      "ins.altAction": "Oberseite des Echo; eingekreist ist die Aktionstaste mit dem Punkt",
      "ins.actionCap": "<b>Aktionstaste</b> (●) gedrückt halten, dann das Netzteil einstecken.",
      "ins.connect": "Verbinden", "ins.flash": "Flashen", "ins.flashUboot": "U-Boot auf boot_a flashen",
      "ins.skipPhase": "U-Boot schon installiert? Diese Phase überspringen",
      "ins.systemLead": "<code>lidar-test-system.ext4</code> kommt über U-Boot-Fastboot auf <code id=\"p2-part\">system_b</code>; lidar startet künftig von dort.",
      "ins.startUboot": "U-Boot-Fastboot starten",
      "ins.ubootAuto": "Nach Phase 1 startet U-Boot meist von selbst in den Fastboot-Modus, weil es noch kein lidar-System gibt, das es starten könnte. Falls nicht:",
      "ins.holdUp": "Halte die <b>Lauter-Taste</b> (+) gedrückt und steck das Netzteil ein. Lass die Taste erst nach ein paar Sekunden los.",
      "ins.altUp": "Oberseite des Echo; eingekreist ist die Lauter-Taste (+)",
      "ins.upCap": "<b>Lauter-Taste</b> (+) gedrückt halten, dann das Netzteil einstecken.", "ins.flashSystem": "System flashen",
      "ins.doneTitle": "Fertig", "ins.doneLead": "Der Echo startet jetzt lidar.", "ins.openUi": "Weboberfläche öffnen",
      "ins.ui1": "Lass das USB-Kabel eingesteckt. Nach etwa 20 Sekunden ist der Echo gestartet und erscheint an diesem Computer als USB-Netzwerkadapter.",
      "ins.openUiBtn": "Weboberfläche öffnen",
      "ins.ui2": "Die Weboberfläche führt dich zuerst durch die Einrichtung: Anmeldung für die Weboberfläche, die Fire-OS-Dateien, die lidar braucht, ein Fire-OS-Image zum Aufbewahren, WLAN, Gerätename und Sprachassistent. Jeden Schritt kannst du überspringen und später nachholen.",
      "ins.netTitle": "Nicht erreichbar?",
      "ins.netLead": "Dein Computer braucht eine eigene Adresse neben der des Echo (<code>169.254.7.2</code>). Die meisten Systeme vergeben sie selbst, das kann eine Minute dauern. Wenn nicht:",
      "ins.netWin": "Drücke Win+R und führe <code>ncpa.cpl</code> aus. Klicke mit der rechten Maustaste auf den neuen Ethernet-Adapter, dann Eigenschaften → Internetprotokoll, Version 4 (TCP/IPv4) → Folgende IP-Adresse verwenden: <code>169.254.7.1</code>, Subnetzmaske <code>255.255.0.0</code>, Standardgateway leer lassen.",
      "ins.netMac": "Systemeinstellungen → Netzwerk → neuer Adapter → Details → TCP/IP: „IPv4 konfigurieren“ auf „Manuell“ stellen, IP-Adresse <code>169.254.7.1</code>, Teilnetzmaske <code>255.255.0.0</code>.",
      "ins.netLinux": "NetworkManager wartet bei der neuen kabelgebundenen Verbindung womöglich weiter auf DHCP. Stell dort die IPv4-Methode auf „Nur Link-Local“. Ohne NetworkManager: <code>sudo ip addr add 169.254.7.1/16 dev &lt;Schnittstelle&gt;</code>; den Namen der Schnittstelle zeigt <code>ip link</code> (oft <code>usb0</code> oder <code>enx…</code>).",
      "ins.wrong": "Wenn etwas schiefgeht",
      "ins.fix1": "<b>U-Boot-Fastboot:</b> Halte beim Einstecken des Netzteils die <b>Lauter-Taste</b> gedrückt und wiederhole dann den Schritt „System“.",
      "ins.fix2": "<b>Kaeru-Fastboot:</b> Halte beim Einstecken des Netzteils die <b>Aktionstaste</b> gedrückt. <code>fastboot flash boot_a &lt;deine boot_a-Sicherung&gt;</code> stellt dann den ursprünglichen Start von Fire OS wieder her.",
      "ins.fix3": "Mehr dazu in der <a id=\"link-install\" target=\"_blank\" rel=\"noopener\">Installationsanleitung</a>.",
      "ins.footText": "Offene Firmware für den Echo Plus (2. Gen.). <a id=\"link-repo\" target=\"_blank\" rel=\"noopener\">Quellcode</a> unter GPL-2.0-only; USB-Zugriff über <a href=\"https://github.com/kdrag0n/fastboot.js\" target=\"_blank\" rel=\"noopener\">fastboot.js</a> (MIT).",
      "ins.legal": "Unabhängiges Projekt; es steht in keiner Verbindung zu Amazon und wird von Amazon weder unterstützt noch gesponsert. Echo und zugehörige Marken sind Marken von Amazon.com, Inc. oder verbundenen Unternehmen. Ohne Gewähr: Du flashst dein Gerät auf eigenes Risiko.",
      "ins.cancel": "Abbrechen",

      "ins.whatBoot": "Android-Boot-Image", "ins.whatExt4": "rohes ext4-Image",
      "ins.available": "Vorhanden", "ins.missing": "Fehlt", "ins.yes": "Ja", "ins.no": "Nein",
      "ins.needSecure": "Öffne diese Seite über https oder, wenn du sie selbst bereitstellst, über http://localhost/.",
      "ins.noUsb": "Dieser Browser unterstützt kein WebUSB. Nimm Chrome, Edge, Brave oder Opera am Computer, oder installiere nach der Installationsanleitung (docs/install.md) mit dem Kommandozeilenwerkzeug fastboot.",
      "ins.checking": "Wird geprüft…", "ins.wrongFile": "Falsche Datei",
      "ins.wrongFileMeta": "{0} ist kein {1}. Erwartet wird {2}.",
      "ins.mismatch": "Prüfsumme falsch", "ins.verified": "Geprüft", "ins.notVerified": "Nicht geprüft",
      "ins.sumsBad": "{0}: passt nicht zu {1}. Die Datei ist beschädigt oder eine andere und wird nicht geflasht",
      "ins.sumsOk": "{0}, passt zu {1}", "ins.relOk": "{0}, passt zu Version {1}",
      "ins.relBad": "{0}: passt nicht zu Version {1}. Der Download ist beschädigt und wird nicht geflasht. Lade die Datei noch einmal herunter",
      "ins.relOther": ": nicht die Datei aus Version {0} (selbst gebaut oder andere Version)",
      "ins.release": "Version {0}", "ins.sumsFrom": "der Prüfsummendatei {0}",
      "ins.progress": "{0}: {1}", "ins.progressOf": "{0}: {1} von {2}",
      "ins.dlFailed": "Download fehlgeschlagen ({0}). Versuch es noch einmal, oder lade die Dateien unter „Alle Releases“ herunter und wähle sie unten aus.",
      "ins.allReleases": "Alle Releases", "ins.whyNone": "noch keine Version veröffentlicht",
      "ins.whyLimit": "GitHub-Anfragelimit für dieses Netzwerk erreicht, neue Anfragen ab {0}", "ins.whyStatus": "GitHub antwortete mit {0}",
      "ins.whyOffline": "keine Verbindung zu GitHub", "ins.whyAsset": "{0} enthält keine brauchbare Datei {1}",
      "ins.dlAsset": "{0} herunterladen ({1})", "ins.notFound": "Nicht gefunden", "ins.unavailable": "Nicht erreichbar",
      "ins.noRelease": "Die neueste Version konnte nicht abgerufen werden ({0}). Lade die Images von der Release-Seite herunter oder bau sie selbst und wähle sie dann unten aus.",
      "ins.getTag": "{0} herunterladen und verwenden",
      "ins.pickBelow": "Lade beide Images herunter und wähle sie dann unten aus. Vor dem Flashen werden sie mit den Prüfsummen der Version abgeglichen.",
      "ins.noSums": "GitHub hat keine Prüfsummen geliefert. Vergleiche die SHA-256 unten selbst mit der Datei SHA256SUMS der Version.",
      "ins.published": "Veröffentlicht am {0}. ", "ins.older": "Ältere Versionen und Versionshinweise: ",
      "ins.noShaLines": "{0} enthält keine SHA-256-Zeilen.", "ins.sumsLoaded": "{0} geladen; die Images werden damit geprüft.",
      "ins.matches": "passt zu {0}", "ins.notVerifiedLong": "Prüfsumme nicht geprüft",
      "ins.noImage": "Noch kein Image. Geh zurück zum Schritt „Images“ und wähle {0} aus.",
      "ins.refusePart": "Auf die Partition {0} schreibt der Installer nicht.", "ins.size4096": "Die Größe des Images ist kein Vielfaches von 4096 Bytes.",
      "ins.sparse": "Das ist bereits ein Sparse-Image; wähle stattdessen das rohe Image.",
      "ins.sending": "Wird übertragen", "ins.writing": "Wird geschrieben", "ins.sendingPiece": "Teil {0} von {1} wird übertragen",
      "ins.writingPiece": "Teil {0} von {1} wird geschrieben",
      "ins.refused": "Der Bootloader lehnt ab: {0}.", "ins.noReason": "kein Grund angegeben",
      "ins.timeout": "Keine Antwort vom Gerät. Zieh das Netzteil ab, starte Fastboot neu und klicke wieder auf „Verbinden“.",
      "ins.denied": "Zugriff verweigert. Beende andere Programme, die auf den Echo zugreifen, etwa fastboot. Unter Windows ist der WinUSB-Treiber nötig, unter Linux eine udev-Regel (Schritt 1).",
      "ins.noDevice": "Kein Gerät ausgewählt. Bleibt die Liste leer, ist der Echo nicht im Fastboot-Modus oder wird nicht erkannt: Prüfe die USB-Verbindung, halte beim Einstecken des Netzteils die Aktionstaste (Schritt „U-Boot“) oder die Lauter-Taste (Schritt „System“) gedrückt und prüfe unter Windows den Treiber (Schritt 1).",
      "ins.lost": "Die USB-Verbindung ist abgebrochen.",
      "ins.confirmTitle": "{0} flashen?", "ins.kvPartition": "Partition", "ins.kvImage": "Image", "ins.kvSize": "Größe",
      "ins.kvChecksum": "Prüfsumme",
      "ins.p1found": "Kaeru-Fastboot",
      "ins.p1wrong": "Das ist U-Boot-Fastboot, U-Boot ist also schon auf boot_a. Überspring diese Phase mit dem Link unten. Für Kaeru-Fastboot ziehst du das Netzteil ab und steckst es mit gedrückter Aktionstaste wieder ein.",
      "ins.p1warn": "Damit wird boot_a ersetzt. Bewahre deine Sicherung von boot_a gut auf: Mit ihr kommst du zu Fire OS zurück.",
      "ins.p1recover": "Es ist nichts verloren: Kaeru-Fastboot hängt nicht von boot_a ab. Zieh das Netzteil ab, steck es mit gedrückter Aktionstaste wieder ein und versuch es noch einmal. Lehnt der Bootloader ab, ist der Echo möglicherweise nicht mit Kaeru entsperrt.",
      "ins.p1done": "U-Boot ist jetzt auf boot_a, der Echo startet neu. Weiter geht es mit dem Schritt „System“.",
      "ins.p2found": "U-Boot-Fastboot",
      "ins.p2wrong": "Das ist Kaeru-Fastboot, nicht U-Boot-Fastboot. Entweder war die Aktionstaste gedrückt, oder U-Boot ist noch nicht auf boot_a (dann zuerst den Schritt „U-Boot“ erledigen). Zieh das Netzteil ab und steck es mit gedrückter Lauter-Taste (+) wieder ein.",
      "ins.p2warn": "Damit wird {0} gelöscht; lidar startet künftig von dort.",
      "ins.p2recover": "U-Boot-Fastboot ist weiterhin erreichbar: Zieh das Netzteil ab, steck es mit gedrückter Lauter-Taste (+) wieder ein und flashe erneut. Ist das System unvollständig, startet U-Boot ohnehin im Fastboot-Modus. Auch Kaeru-Fastboot (Aktionstaste) bleibt verfügbar.",
      "ins.p2done": "Das System ist installiert; der Echo startet jetzt lidar.",
      "ins.noPart": "Dieses U-Boot hat keine Partition {0}.", "ins.tooBig": "Das Image ({0}) ist größer als {1} ({2}).",
      "ins.refuseSlot": "Slot {0} ist nicht zulässig.", "ins.selectSlot": "Slot {0} wird als Start-Slot gesetzt", "ins.rebooting": "Neustart",
      "ins.flashing": "Wird geflasht…", "ins.unknown": "Unbekanntes Gerät", "ins.wrongMode": "Falscher Modus", "ins.cannot": "Flashen nicht möglich",
      "ins.connected": "{0} verbunden", "ins.notConnected": "Nicht verbunden", "ins.done": "Fertig", "ins.disconnected": "Getrennt",
      "ins.st.done": "erledigt", "ins.st.skipped": "übersprungen", "ins.imgCount": "{0} von {1} Images",
      "ins.connectFirst": "Zuerst mit {0} verbinden.",
      "ins.pickDl": "Heruntergeladene Dateien auswählen", "ins.pickFiles": "Image-Dateien auswählen",
      "ins.unknownMsg": "Unbekanntes Fastboot-Gerät: weder Kaeru auf einem Echo Plus 2. Gen. noch das U-Boot von lidar. Es wurde nichts geschrieben. Steck andere Fastboot-Geräte ab und versuch es noch einmal.",
      "ins.nothing": "{0} Es wurde nichts geschrieben.", "ins.failed": "Fehlgeschlagen: {0}\n{1}", "ins.pct": "{0}, {1} %", "ins.doneProg": "Fertig",
      "ins.fileProto": "Öffne diese Seite über https oder über einen lokalen Webserver (zum Beispiel \"python -m http.server\" in diesem Ordner, dann http://localhost:8000/install.html). Direkt als Datei geöffnet funktioniert sie nicht.",
    },
  };

  let lang = document.documentElement.lang === "de" ? "de" : "en";   // chosen before the first paint
  const hooks = [];
  const ATTRS = [["data-i18n-aria", "aria-label"], ["data-i18n-title", "title"], ["data-i18n-alt", "alt"]];

  /* The text of key in the current language, {0}, {1}, ... filled from args. */
  function t(key, args) {
    const s = STRINGS[lang][key] ?? STRINGS.en[key] ?? key;
    return args == null ? s : s.replace(/\{(\d)\}/g, (m, i) => args[i] ?? m);
  }

  /* A number with d decimals, with a decimal comma in German. */
  function fix(n, d) {
    const s = n.toFixed(d);
    return lang === "de" ? s.replace(".", ",") : s;
  }

  const locale = () => (lang === "de" ? "de-DE" : "en-GB");

  /* The markup in the current language; English comes from the markup itself, the first time. */
  function translate() {
    document.documentElement.lang = lang;
    for (const e of document.querySelectorAll("[data-i18n]")) {
      const k = e.dataset.i18n;
      if (!(k in STRINGS.en)) STRINGS.en[k] = e.innerHTML;
      e.innerHTML = t(k);
    }
    for (const [a, attr] of ATTRS) {
      for (const e of document.querySelectorAll("[" + a + "]")) {
        const k = e.getAttribute(a);
        if (!(k in STRINGS.en)) STRINGS.en[k] = e.getAttribute(attr);
        e.setAttribute(attr, t(k));
      }
    }
    for (const b of document.querySelectorAll(".langsw button")) b.setAttribute("aria-checked", String(b.dataset.lang === lang));
  }

  function setLang(l) {
    if (l === lang) return;
    lang = l;
    try { localStorage.setItem("lang", l); } catch (e) { /* private mode */ }
    translate();
    for (const f of hooks) f();
  }

  translate();
  for (const g of document.querySelectorAll(".langsw")) {
    g.hidden = false;           // without JavaScript there is nothing to switch
    for (const b of g.querySelectorAll("button")) b.addEventListener("click", () => setLang(b.dataset.lang));
  }

  window.i18n = {
    t, fix, locale,
    get lang() { return lang; },
    /* fn runs after every change of language: what the page wrote itself, written again */
    onChange(fn) { hooks.push(fn); },
  };
})();
