# Guide utilisateur — mMTP

Version 1.0.0 · DESKTOP MAC TOOLKIT · macOS 14+ (Apple Silicon)

## 1. Présentation

mMTP monte le stockage des tablettes Android (comme la Huion X50) et des téléphones Android branchés en USB directement comme des volumes natifs dans le Finder macOS. Aucune extension noyau (kext), aucun macFUSE et aucun débogage USB (ADB) ne sont nécessaires.

## 2. Premier branchement

1. Lancez **mMTP** depuis `~/Applications/Applications Personnelles`.
2. Branchez la tablette ou le téléphone en USB sur le Mac.
3. Déverrouillez l'écran Android et ouvrez la notification USB système.
4. Sélectionnez **Transfert de fichiers (MTP)**.
5. L'appareil apparaît dans la colonne de gauche. Si le montage automatique est actif, ses volumes s'ouvrent dans le Finder sous `/Volumes/`.

Si l'appareil est branché en mode « Charge uniquement », mMTP affiche un bandeau **Autorisation MTP requise** avec un bouton **Réessayer**.

## 3. Fenêtre principale

- **Barre supérieure** : état du pont WebDAV local (`127.0.0.1:<port>`), bouton **Actualiser USB** et accès aux **Réglages**.
- **Appareils USB (MTP)** : liste des appareils détectés avec leur nombre de volumes et leur état (`Monté`, `Disponible`, `Autorisation requise`).
- **Actions rapides** : `Tout monter`, `Tout éjecter`, `Ouvrir Finder`, `Journal`.
- **Pont MTP ↔ WebDAV** : adresse locale active et commandes `Redémarrer` / `Arrêter`.
- **Volumes de l'appareil** : espace utilisé et libre, point de montage Finder, actions `Ouvrir dans le Finder`, `Monter dans le Finder` et `Éjecter`.
- **Comportement par appareil** : montage automatique, ouverture du Finder au montage et affichage des fichiers cachés (commençant par `.`).
- **Activité du pont WebDAV** : opérations récentes de lecture, d'écriture, de montage et de détection USB.

## 4. Barre de menus

L'icône verte dans la barre de menus indique le nombre de volumes actuellement montés. Un clic ouvre le menu rapide pour ouvrir un volume dans le Finder, monter ou éjecter un stockage, actualiser les ports USB ou accéder aux réglages.

## 5. Réglages

- **Général** : thème (Clair sable, Sombre, Auto), présence macOS (Dock, Barre de menus ou Les deux), langue (Système, Français, English, Español, Italiano) et lancement à l'ouverture de session.
- **Montage** : montage automatique global, ouverture du Finder au montage et éjection propre à la fermeture de l'application.
- **WebDAV** : choix d'un port local automatique ou fixe sur `127.0.0.1`.
- **Mises à jour** : vérification quotidienne sur GitHub Releases, vérification de la signature Developer ID et installation automatique hors transfert.

## 6. Dépannage

- **Interface USB occupée** : fermez *Transfert d'images* (`Image Capture`) ou toute autre application utilisant le protocole PTP/MTP, puis cliquez sur **Réessayer**.
- **Aucun volume affiché** : vérifiez que l'écran Android est déverrouillé et que le mode USB est bien sur *Transfert de fichiers (MTP)*.
- **Déconnexion imprévue du câble** : mMTP détecte le retrait USB et démonte automatiquement le volume Finder correspondant.
