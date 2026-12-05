# xtremflow

Application IPTV web auto-hébergée (API Xtream Codes) : un client Flutter Web servi par un serveur Rust qui proxifie les flux, transcode avec FFmpeg et programme les enregistrements.

## Structure

- `lib/` : client Flutter Web (ordinateur) : `core/` (modèles, thème, widgets partagés, routeur, clients API), `features/` (auth, admin, iptv).
- `lib/mobile/` : écrans pour téléphone.
- `web/` : page hôte, lecteurs HTML dans des iframes (`player.html`, `player_lite.html`, `player_mobile.html`), logique commune `xf-player-core.js`, bibliothèques embarquées (`vendor/` : hls.js, mpegts.js), manifeste PWA.
- `server/` : serveur Rust (crate `xtremflow-server`, axum + SQLite) : `src/api/` (handlers), `src/services/` (enregistrements, sessions FFmpeg, XMLTV), `src/db.rs`.
- `test/` : tests Dart (`test/chrome/` tourne dans Chrome), tests Node du lecteur (`test/web/`).

## Vérifier avant de proposer une pull request

À la racine :

```bash
flutter analyze --no-fatal-infos
flutter test
flutter test --platform chrome test/chrome
node --test "test/web/*_test.mjs"
flutter build web --release
```

Dans `server/` :

```bash
cargo fmt --check
cargo clippy -- -D warnings
cargo test
```

La CI utilise Flutter 3.47.6 (version épinglée dans le `Dockerfile`). `flutter analyze` et `flutter pub get` peuvent modifier `analysis_options.yaml` : le restaurer avec `git checkout analysis_options.yaml` avant de commiter. Les tests Chrome ont besoin de `CHROME_EXECUTABLE`.

## Conventions

- Commentaires, messages d'interface et journal des modifications en français.
- Routage du serveur en cascade (`server/src/http.rs`) : chaque étage (API, proxy Xtream, streaming, fichiers statiques) répond ou passe la main à l'étage suivant par un 404/405. Une nouvelle route doit respecter cet ordre.
- Aucun identifiant (mot de passe, jeton, compte d'abonnement, adresse privée) dans un fichier, un test, un commentaire ou un message de commit ; les journaux du serveur masquent déjà les identifiants Xtream.
- Tags d'image mouvants : `:latest` et les tags de version de FFmpeg ou des images de base changent sans prévenir ; ne pas en déduire qu'un comportement est stable, et épingler quand la reproductibilité compte.
- Travailler sur une branche, ouvrir une pull request ; ne pas pousser sur `main`. Mettre à jour `CHANGELOG.md` (section « Non publié »).

## Déploiement

L'image `ghcr.io/r0m1k3/xtremflow:latest` est publiée par le workflow « Docker Publish » à chaque fusion dans `main` (après la CI). Le propriétaire met ensuite à jour son conteneur. Le `Dockerfile` construit le client Flutter, compile le serveur Rust puis assemble l'image d'exécution ; `entrypoint.sh` règle les droits des volumes et lance le serveur.
