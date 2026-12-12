# Flash

A spaced-repetition flashcard app for iPhone and iPad, modelled on AnkiDroid. It also carries the Realtime Voice Writing Block 1 study guide and a ready-made deck built from it.

## Features

- **Anki decks:** import `.apkg` and `.colpkg` files exported from Anki or AnkiDroid. Notes, cards, scheduling, review history, images and audio all come across. You can import from the + menu, or open a file from Files, Mail, Safari or AirDrop.
- **Study:** an SM-2 scheduler like Anki's, with learning and relearning steps, Again/Hard/Good/Easy buttons showing the next interval, undo, bury, suspend, type-in answers, cloze cards, audio playback and dark mode.
- **Decks:** nested decks (`Parent::Child`) with new/learning/review counts, plus create, rename and delete.
- **Notes:** add and edit notes with the Basic, Basic (and reversed) and Cloze note types, or any note type that came in with an import.
- **Browse:** search notes and tags, filter by deck, edit, suspend, change deck, reset to new, delete.
- **Stats:** today's reviews, time and accuracy, plus a 7-day forecast.
- **Settings:** daily limits, learning steps, intervals, ease, and backups (an SQLite file you can share).
- **Voice Writing Block 1:** a Guide tab holds the full study guide, with find-in-page. A bundled deck has 266 notes:
  - the 75 legal terms
  - the brief forms and Q&A brief forms, both directions
  - punctuation rules, word usage, error rules, technique, homework and test rules

## Export tip

Before exporting from Anki or AnkiDroid, tick **"Support older Anki versions"**. Flash reads that legacy format. It can't yet read Anki's newest compressed format.

## Install (sideload)

1. Every push to `main` builds an unsigned `Flash.ipa` with GitHub Actions. Download it from **Releases**.
2. Install it with **AltStore**, **SideStore** or **Sideloadly**, which sign it with your Apple ID.
3. With a free Apple ID you have to re-sign the app every 7 days. AltStore and SideStore can do this automatically.

Your cards live only on the device, so make a backup from Settings before you reinstall or delete the app.

## Build locally

```sh
brew install xcodegen
xcodegen generate
open Flash.xcodeproj
```

## Not included (vs AnkiDroid)

- AnkiWeb sync
- Add-ons
- Anki's newest (zstd) export format
- Editing note types and templates in the app
- The FSRS scheduler
