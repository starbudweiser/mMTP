# Guide utilisateur de mMTP

Version 1.0.2 · DESKTOP MAC TOOLKIT · macOS 14 ou plus (Apple Silicon)

## 1. Présentation

mMTP monte le stockage des tablettes et des téléphones Android branchés en USB comme des volumes dans le Finder. Il ne demande ni extension noyau, ni macFUSE, ni débogage USB (ADB), ni application sur l'appareil.

## 2. Premier branchement

1. Téléchargez l'archive depuis [les versions publiées](https://github.com/starbudweiser/mMTP/releases), décompressez-la, glissez mMTP dans Applications et ouvrez-le.
2. Branchez la tablette ou le téléphone avec un câble USB qui transporte les données.
3. Déverrouillez l'écran Android et ouvrez la notification USB.
4. Choisissez **Transfert de fichiers (MTP)**.
5. L'appareil apparaît dans la colonne de gauche. Avec le montage automatique, ses volumes s'ouvrent dans le Finder.

Si l'appareil reste en « Charge uniquement », mMTP affiche le bandeau **Autorisation MTP requise** et un bouton **Réessayer**.

## 3. Fenêtre principale

![Fenêtre principale](img/main-fr.png)

- Barre supérieure : adresse du pont local (`127.0.0.1:<port>`), **Actualiser USB** et les réglages.
- Appareils USB : nombre de volumes et état (Monté, Disponible, Autorisation requise, Erreur).
- Actions rapides : **Tout monter**, **Tout éjecter**, **Ouvrir Finder** (premier volume monté). Le bouton **Journal** n'ouvre encore rien ; l'activité récente est dans la carte de droite.
- Pont MTP ↔ WebDAV : **Redémarrer** et **Arrêter** éjectent d'abord les volumes.
- Volumes : espace utilisé et libre, montage, ouverture, éjection.
- Comportement, réglé pour chaque appareil : montage automatique, ouverture du Finder au montage, fichiers cachés (noms commençant par un point).
- Activité : opérations récentes et débit.

## 4. Barre de menus

L'icône Android verte indique le nombre de volumes montés. Son menu ouvre la fenêtre, ouvre, monte ou éjecte chaque volume, éjecte tout, actualise les appareils USB et donne accès aux réglages, à la fenêtre À propos et à la commande Quitter.

## 5. Travailler dans le Finder

Le volume porte le nom de l'appareil, en minuscules avec des tirets, suivi d'un numéro s'il y a plusieurs stockages. Vous y copiez, créez des dossiers, renommez, déplacez et supprimez comme sur un disque.

- La suppression est définitive : il n'y a pas de corbeille sur l'appareil.
- Quand vous remplacez un fichier, l'ancien n'est supprimé qu'une fois le nouveau écrit ; il faut la place pour les deux. Après une coupure, des fichiers commençant par `mmtp-new-` ou `mmtp-old-` peuvent rester sur l'appareil : vérifiez leur contenu avant de les supprimer.
- Au-delà d'environ 4 Go, la copie est refusée ou échoue.
- Chaque fichier transite par la mémoire du Mac.
- La liste d'un dossier est gardée 30 secondes : un fichier créé sur la tablette peut mettre ce temps à apparaître.
- Les fichiers techniques de macOS (`.DS_Store`, `._*`) ne sont pas écrits sur l'appareil.
- Éjectez avant de débrancher, et ne quittez pas mMTP pendant une copie.

## 6. Réglages

- **Général** : thème (Clair sable, Sombre, Auto), affichage (Dock, barre de menus ou les deux), langue (Système, Français, English, Español, Italiano), lancement à l'ouverture de session. En mode Dock seul, fermer la fenêtre quitte l'appli.
- **Montage** : montage automatique, ouverture du Finder, éjection à la fermeture. Les trois sont actifs par défaut ; les deux premiers servent aux appareils pas encore réglés un par un.
- **WebDAV** : port local automatique ou fixe (1024 ou plus), appliqué après **Redémarrer**.
- **Mises à jour** : recherche quotidienne sur GitHub, vérification de la signature Developer ID, installation après la fin des copies.

## 7. Dépannage

| Problème | Que faire |
| --- | --- |
| Interface USB occupée | Fermez Transfert d'images ou tout autre logiciel MTP, puis **Réessayer**. |
| Aucun volume | Déverrouillez l'appareil et vérifiez le mode Transfert de fichiers. |
| Appareil absent | Essayez un autre câble ou un autre port, puis **Actualiser USB**. |
| Volume qui ne répond plus | Éjectez-le ou redémarrez le pont. |
| Câble retiré | mMTP démonte le volume. Un fichier en cours de copie est incomplet. |

## 8. Confidentialité, licence et soutien

Le pont n'écoute que sur `127.0.0.1`, avec un mot de passe tiré au hasard à chaque lancement. mMTP n'a ni compte ni statistiques d'usage ; sa seule connexion à Internet sert aux mises à jour. Les réglages sont dans `~/Library/Application Support/mMTP`.

Licence MIT, en l'état et sans garantie. ♥ Le soutien est facultatif : [GitHub Sponsors](https://github.com/sponsors/starbudweiser).
