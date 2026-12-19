# Come funziona il TV Box (Italiano)

## Cosa si vede sulla TV

Quattro "canali" a schermo intero, cambiati con il telecomando della TV (HDMI CEC, vedi [cec-channel-switcher.md](cec-channel-switcher.md)):

1. **Foto:** presentazione di un album condiviso di Google Photos. Ogni foto viene caricata direttamente da Google alla misura della TV; sul box non si salva niente.
2. **Meteo:** condizioni attuali, prossime 12 ore e 5 giorni, da [Open-Meteo](https://open-meteo.com) (niente account, pubblicità o richieste di cookie).
3. **Casa:** termostati e sensori porta da Home Assistant. Dai a un'entità l'etichetta `tvbox` in Home Assistant per mostrare solo quelle etichettate (anche sensori, luci e interruttori).
4. **Notizie:** i titoli di oggi di ANSA e Il Fatto Quotidiano in un'unica lista (dai loro feed RSS pubblici), divisi in mattina, pomeriggio e sera. Con ▲ ▼ del telecomando scegli un titolo, OK lo apre con il testo, Indietro lo chiude. Solo i titoli; aggiornati ogni 10 minuti.

## Cosa gira sul Raspberry Pi

| Componente | Cosa fa |
|------------|---------|
| **labwc + login automatico LightDM** | Avvia la sessione video all'accensione, senza login. Ordine di avvio: prima l'immagine di avvio, che resta finché il Wi-Fi è connesso e il telecomando è in ascolto; poi il canale 1 si apre sopra la stessa immagine, così il desktop del Raspberry Pi non compare mai. |
| **tvbox-web** (`127.0.0.1:8090`, raggiungibile solo dal Pi stesso) | Serve le pagine, scarica i titoli delle notizie e legge l'elenco delle foto dell'album ogni 30 minuti. Tiene l'ultimo elenco valido, così un calo del Wi-Fi o un riavvio senza internet non lasciano la TV nera. |
| **Chromium** (finestre kiosk) | Mostra le pagine a schermo intero. Il canale 1 parte all'accensione, i canali 2, 3 e 4 alla prima pressione del loro tasto. |
| **Home Assistant** (facoltativo, `:8123`) | Legge termostati e sensore porta dal Sonoff Zigbee Bridge (account eWeLink). La pagina meteo li mostra nel riquadro *Casa*. I nuovi dispositivi si aggiungono dalla sua interfaccia web. |
| **cec-channel** | Ascolta il telecomando e porta in primo piano la finestra giusta. Passa al canale successivo ogni minuto; qualsiasi tasto del telecomando lo ferma per 5 minuti. |
| **Aggiornamenti notturni** (ore 3:00) | `apt` update e upgrade. |

## Dove sono le foto

Solo su Google Photos. Il link dell'album è salvato sul Pi in `~/.config/tvbox/gphotos-album`; per cambiare album esegui `./scripts/install-tvbox.sh -a <nuovo link>`.

Come aggiungere foto: [Adding photos](adding-photos.md) · [Come aggiungere foto](come-aggiungere-foto.md).
