# Transparenz

Stand: 11.10.2026 · Entwurf vor Veröffentlichung

Meetfacts (Quill) zeichnet Besprechungen auf und verarbeitet sie auf Ihrem Mac. Diese Seite erklärt die Grenzen dieses Versprechens.

## Womit wir Geld verdienen

Vorgesehen ist der einmalige Verkauf einer Pro-Lizenz über Polar. Kein Abonnement und keine automatische Verlängerung. Wir verkaufen keine Gesprächsdaten. Werbung, Affiliate-Links und bezahlte Platzierungen sind für App und statische Website nicht vorgesehen. Kontakt- und Lizenzdaten können dennoch verarbeitet werden; „wir haben keine Daten über Sie“ wäre deshalb falsch.

## Was lokal bleibt — und wann Daten weitergehen

Aufnahme, Parakeet-Transkription und Sprecherdiarisierung laufen lokal. Wir betreiben keinen Dienst zum Empfang Ihrer Gesprächsaufnahmen. Es gibt jedoch folgende Verbindungen:

| Anlass | Empfänger | Daten |
| --- | --- | --- |
| Herunterladen von Parakeet- und Sprecherdiarisierungsmodellen | Hugging Face, USA | IP-Adresse, Modellressource, technische Anfrageinformationen; keine Aufnahme |
| Sparkle-Updateprüfung und Download | GitHub, USA | IP-Adresse, Anfragekennungen/App-Version; keine Gesprächsinhalte |
| Geplanter Online-Lizenzdienst, nur mit gekaufter Lizenz | Polar, USA | Lizenz- und Organisationskennung, gewählte Gerätebezeichnung, App/Version beziehungsweise Aktivierungskennung, IP-Adresse; keine Gesprächsinhalte |
| oMLX-Zusammenfassung | Ihr eingestellter Host | Transkripttext, gegebenenfalls Besprechungstitel und Teilnehmernamen; Modellabfragen und gegebenenfalls API-Autorisierung |

Zusammenfassungen werden standardmäßig auf diesem Mac berechnet; der Standardserver ist `http://127.0.0.1:8000`. Wenn Sie Meetfacts auf ein oMLX auf einem anderen Rechner verweisen, erfolgt die Verbindung standardmäßig über HTTPS. Unverschlüsseltes HTTP müssen Sie ausdrücklich für genau diese Adresse erlauben. Ohne diese Freigabe sendet Meetfacts an einen externen HTTP-Server weder Transkripttext, Besprechungstitel, Teilnehmernamen noch API-Autorisierung; auch Modellabfragen werden blockiert. Die Freigabe wird vor jeder Anfrage erneut geprüft; ihr Widerruf stoppt die nächste Anfrage. HTTPS schützt den Übertragungsweg. Der gewählte Server erhält die übermittelten Inhalte; Zugriffsschutz und Speicherung dort werden dadurch nicht garantiert. Eine pauschale Zusage „nichts wird hochgeladen“ trifft auf einen selbst gewählten externen Server nicht zu.

Der geplante Online-Lizenzdienst ist vom bisherigen Offline-Lizenzsystem getrennt. Der aktuelle geprüfte Hauptzweig enthält den Online-Dienst, verweigert eine Aktivierung mit den noch vorhandenen Platzhalterkennungen aber lokal. Ältere Quill-Builds nutzen ein Offline-Lizenzsystem. Kostenlose Nutzung und Testphase benötigen kein Konto bei uns; Modell- und Updateverbindungen können dennoch entstehen.

## Kalender, Erinnerungen und eigene Exporte

Optional liest Meetfacts über EventKit Kalendertermine und speichert ausgewählte Besprechungsmetadaten zur Sitzung. Es kann Aufgaben in Erinnerungen schreiben und exportierte Aufgaben als erledigt markieren. Beide Integrationen benötigen eine macOS-Freigabe. Ihre Kalender- und Erinnerungsaccounts können diese Daten selbst synchronisieren. Ein externer oMLX-Host kann Titel und Teilnehmernamen als Kontext erhalten.

Auch synchronisierte Aufnahmeordner, Sicherungskopien und eigene Automatisierungen liegen außerhalb einer uneingeschränkten „nur auf diesem Mac“-Zusage. Eine Sitzung im Papierkorb ist noch nicht endgültig gelöscht; exportierte Erinnerungen bleiben gesondert bestehen.

## Was die App nicht zuverlässig entscheiden kann

Spracherkennung und Sprecherzuordnung können irren. KI-Zusammenfassungen können falsche Beschlüsse, Namen oder Aufgaben enthalten. Prüfen Sie Ergebnisse gegen die Aufnahme. Die App prüft nicht, ob andere Personen einer Aufnahme zugestimmt haben, und entscheidet nicht über Ihre Rechtsgrundlage.

Für den geprüften App-Stand wurden keine Analyse-, Crashreporting- oder Telemetriedienste festgestellt; Sparkle-Systemprofiling ist nicht aktiviert. Das ist eine Aussage über diesen Stand, keine Garantie über unkontrollierte Änderungen von Drittsoftware.

## Wie diese Texte entstanden sind

Diese Rechtstexte wurden mit KI-Unterstützung erstellt und anhand von Quelltext sowie dokumentierten Entscheidungen geprüft. Eine anwaltliche Prüfung ist damit nicht verbunden. Automatische Transkripte und Zusammenfassungen sind KI-Ergebnisse und können Fehler enthalten.

## Fehler melden

Schreiben Sie an [info@weidhaus.com](mailto:info@weidhaus.com), wenn Angaben nicht stimmen. Die Einzelheiten zu Empfängern und Rechten stehen in der [Datenschutzerklärung](/datenschutz/); die Konditionen stehen in den [Nutzungsbedingungen](/nutzungsbedingungen/).
