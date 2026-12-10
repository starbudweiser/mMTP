# mMTP

Mount your Android devices and MTP tablets (including Huion X50) as native macOS Finder volumes over USB, with no kernel extension and no macFUSE.

## About

**mMTP** is part of the **DESKTOP MAC TOOLKIT**.

- **Authors:** Starbudweiser & Gemini (Google)
- **License:** MIT License. © 2026 Starbudweiser.
- **Disclaimer:** Provided as-is, without warranty.
- In-app details are available from the **About mMTP** menu item.

---

## Fonctionnement

mMTP détecte automatiquement les appareils Android branchés en USB via IOKit et le protocole MTP 1.1 standard, sans débogage USB (ADB) et sans application compagnon à installer sur la tablette.

1. Détection USB hot-plug des interfaces MTP (tablettes Huion X50, smartphones Android, baladeurs).
2. Ouverture d'une session MTP 1.1 directe sur les endpoints Bulk IN/OUT.
3. Exposition de chaque volume (stockage interne, carte SD) sur un pont HTTP/WebDAV local (`127.0.0.1`).
4. Montage et éjection natifs dans `/Volumes/` via NetFS / `mount_webdav`.

## Utilisation

1. Branchez votre tablette Huion X50 ou votre téléphone Android en USB.
2. Déverrouillez l'écran de l'appareil et choisissez **Transfert de fichiers (MTP)** dans la notification USB Android.
3. Le stockage interne et la carte SD apparaissent dans mMTP puis se montent dans le Finder.
4. Cliquez sur **Éjecter** dans mMTP ou dans la barre de menus avant de débrancher le câble.

## Langues et apparence

- Quatre langues intégrées : français, anglais, espagnol, italien (langue du système par défaut, repli sur l'anglais).
- Thèmes **Sombre** et **Clair sable**, présence réglable dans le Dock, la barre de menus ou les deux.
- Mises à jour automatiques vérifiées par signature Developer ID depuis GitHub Releases.

## Compilation locale

```bash
chmod +x build_app.sh release.sh
./build_app.sh        # compile, signe et installe dans ~/Applications/Applications Personnelles
DEV=1 ./build_app.sh  # compile la version isolée mMTP Dev.app
```

La documentation détaillée est disponible dans [docs/GUIDE_UTILISATEUR.md](docs/GUIDE_UTILISATEUR.md) et en PDF dans [docs/mMTP_Guide_Utilisateur.pdf](docs/mMTP_Guide_Utilisateur.pdf).

## Support / Soutenir

Si mMTP vous est utile, vous pouvez soutenir le projet sur [GitHub Sponsors](https://github.com/sponsors/starbudweiser).
