"""mMTP, document « Guide d'utilisation » (FR | EN)."""
from socle_pdf import *

d = Doc("guide", ("Guide d'utilisation", "User Guide"), "cover-guide.jpg")
d.cover(("Brancher un appareil Android, travailler sur ses fichiers dans le Finder, régler mMTP et dépanner.",
         "Plug in an Android device, work with its files in Finder, set mMTP up and troubleshoot."))
d.toc()

# 1
d.opener("1", ("Premier branchement", "First connection"),
         ("Installer l'appli et autoriser l'accès côté Android.", "Install the app and allow access on the Android side."),
         "plug.jpg", ("Démarrage", "Getting started"))
d.add(title(("Démarrage", "Getting started"), ("Installer et brancher", "Install and plug in")) +
      steps([("Télécharger l'archive depuis <b>github.com/starbudweiser/mMTP/releases</b>, la décompresser, glisser mMTP dans Applications et l'ouvrir.",
              "Download the archive from <b>github.com/starbudweiser/mMTP/releases</b>, unzip it, drag mMTP to Applications and open it."),
             ("Brancher la tablette ou le téléphone avec un câble USB qui transporte les données.", "Connect the tablet or phone with a USB cable that carries data."),
             ("Déverrouiller l'écran Android.", "Unlock the Android screen."),
             ("Dans la notification USB, choisir <b>Transfert de fichiers (MTP)</b>.", "In the USB notification, choose <b>File Transfer (MTP)</b>."),
             ("L'appareil apparaît à gauche. Avec le montage automatique, ses volumes s'ouvrent dans le Finder.",
              "The device appears on the left. With auto-mount on, its volumes open in Finder.")]),
      ("Démarrage", "Getting started"))
d.add(title(("Démarrage", "Getting started"), ("Sans appareil, ou sans autorisation", "No device, or not allowed yet")) +
      shot("empty", ("Sans appareil branché, la fenêtre rappelle les trois étapes.", "With nothing plugged in, the window lists the three steps."), width="82%") +
      shot("auth", ("Appareil branché mais pas autorisé : choisir « Transfert de fichiers » puis Réessayer.",
                    "Device plugged in but not allowed: choose File Transfer, then Retry."), width="82%"),
      ("Démarrage", "Getting started"))

# 2
d.opener("2", ("La fenêtre et la barre de menus", "The window and the menu bar"),
         ("Où trouver chaque commande.", "Where each command lives."),
         "window.jpg", ("Fenêtre", "Window"), right=True)
d.add(title(("Fenêtre", "Window"), ("Vue d'ensemble", "Overview")) +
      shot_marked("main", [(22, 7.5), (20, 35), (21, 80), (48, 27), (52, 45), (94, 45)],
          [("Appareils détectés et leur état.", "Detected devices and their state."),
           ("Actions rapides : Tout monter, Tout éjecter, Ouvrir Finder (premier volume monté). Le bouton Journal n'ouvre encore rien.",
            "Quick actions: Mount all, Eject all, Open Finder (first mounted volume). The Logs button does not open anything yet."),
           ("Pont local : adresse, Redémarrer, Arrêter. Les deux éjectent d'abord les volumes.", "Local bridge: address, Restart, Stop. Both eject the volumes first."),
           ("Volumes : espace utilisé et libre, monter, ouvrir, éjecter.", "Volumes: used and free space, mount, open, eject."),
           ("Comportement de l'appareil : montage automatique, ouverture du Finder, fichiers cachés (noms commençant par un point).",
            "Device behavior: auto-mount, open Finder, hidden files (names starting with a dot)."),
           ("Activité récente du pont et débit.", "Recent bridge activity and speed.")]),
      ("Fenêtre", "Window"))
d.add(title(("Barre de menus", "Menu bar"), ("Sans ouvrir la fenêtre", "Without opening the window")) +
      text("L'icône Android verte affiche le nombre de volumes montés. Son menu permet d'ouvrir la fenêtre, puis, pour chaque appareil, d'ouvrir, monter ou éjecter un volume.",
           "The green Android icon shows the number of mounted volumes. Its menu opens the window and, for each device, opens, mounts or ejects a volume.") +
      bullets([("Tout éjecter, quand au moins un volume est monté.", "Eject all, when at least one volume is mounted."),
               ("Actualiser les appareils USB.", "Refresh USB devices."),
               ("Réglages, À propos, Quitter.", "Settings, About, Quit.")]) +
      note(("En mode Dock seul, l'icône de la barre de menus disparaît et fermer la fenêtre quitte l'appli.",
            "In Dock-only mode the menu bar icon goes away and closing the window quits the app.")),
      ("Barre de menus", "Menu bar"))

# 3
d.opener("3", ("Travailler dans le Finder", "Working in Finder"),
         ("Copier, ranger, supprimer, et les précautions à prendre.", "Copy, sort, delete, and what to watch out for."),
         "folders.jpg", ("Fichiers", "Files"))
d.add(title(("Fichiers", "Files"), ("Vos fichiers", "Your files")) +
      text("Le volume porte le nom de l'appareil, en minuscules avec des tirets. S'il y a plusieurs stockages, un numéro s'ajoute. Vous y copiez, créez des dossiers, renommez, déplacez et supprimez comme sur un disque.",
           "The volume is named after the device, in lowercase with hyphens. With several storages, a number is added. You copy, create folders, rename, move and delete as on a drive.") +
      bullets([("La suppression est définitive : il n'y a pas de corbeille sur l'appareil.", "Deleting is final: the device has no Trash."),
               ("Les fichiers techniques de macOS (.DS_Store, « ._ ») restent sur le Mac et ne sont pas écrits sur l'appareil.",
                "macOS housekeeping files (.DS_Store, “._”) stay on the Mac and are not written to the device."),
               ("La liste d'un dossier est gardée 30 secondes : un fichier créé sur la tablette peut mettre ce temps à apparaître.",
                "A folder listing is kept for 30 seconds: a file created on the tablet may take that long to show."),
               ("Les opérations sur un même appareil passent une à la fois.", "Operations on one device run one at a time.")]),
      ("Fichiers", "Files"))
d.add(title(("Précautions", "Precautions"), ("Avant de copier", "Before you copy")) +
      table((["Situation", "Ce qu'il faut savoir"], ["Situation", "What to know"]),
            [(["Remplacer un fichier", "L'ancien n'est supprimé qu'une fois le nouveau écrit. Il faut la place pour les deux sur l'appareil."],
              ["Replacing a file", "The old one is deleted only once the new one is written. The device needs room for both."]),
             (["Très gros fichier", "Au-delà d'environ 4 Go, la copie est refusée ou échoue."], ["Very large file", "Above about 4 GB the copy is refused or fails."]),
             (["Mémoire", "Le fichier transite en mémoire : prévoyez-en assez pour les gros."], ["Memory", "The file passes through memory: allow enough for large ones."]),
             (["Débrancher", "Éjectez d'abord. Quitter mMTP ou arrêter le pont pendant une copie l'interrompt."],
              ["Unplugging", "Eject first. Quitting mMTP or stopping the bridge during a copy interrupts it."])]) +
      text("Après une coupure, des fichiers commençant par mmtp-new- ou mmtp-old- peuvent rester sur l'appareil : vérifiez leur contenu avant de les supprimer.",
           "After an interruption, files starting with mmtp-new- or mmtp-old- may remain on the device: check their content before deleting them.") +
      note(("Si le câble est retiré sans éjection, mMTP démonte le volume. Un fichier en cours de copie est alors incomplet.",
            "If the cable is pulled without ejecting, mMTP unmounts the volume. A file being copied is then incomplete.")),
      ("Précautions", "Precautions"))

# 4
d.opener("4", ("Réglages", "Settings"),
         ("Apparence, montage, port local et mises à jour.", "Appearance, mounting, local port and updates."),
         "settings.jpg", ("Réglages", "Settings"), right=True)
d.add(title(("Réglages", "Settings"), ("Général et montage", "General and mounting")) +
      shot("set-general", ("Thème (Clair sable, Sombre, Auto), affichage dans le Dock, la barre de menus ou les deux, langue et lancement à l'ouverture de session.",
                           "Theme (sand Light, Dark, Auto), presence in the Dock, menu bar or both, language and launch at login."), width="92%") +
      shot("set-mount", ("Ces trois options sont actives par défaut. Les deux premières servent aux appareils pas encore réglés un par un.",
                         "All three are on by default. The first two apply to devices you have not set individually."), width="92%"),
      ("Réglages", "Settings"))
d.add(title(("Réglages", "Settings"), ("Port et mises à jour", "Port and updates")) +
      shot("set-webdav", ("Port automatique par défaut. Un port fixe (1024 ou plus, 49152 proposé) s'applique après Redémarrer.",
                          "Automatic port by default. A fixed port (1024 or above, 49152 suggested) applies after Restart."), width="92%") +
      shot("set-updates", ("Recherche quotidienne sur GitHub. La signature Developer ID est vérifiée, et l'installation attend la fin des copies.",
                           "Daily check on GitHub. The Developer ID signature is verified, and installation waits for copies to finish."), width="92%"),
      ("Réglages", "Settings"))

# 5
d.opener("5", ("Dépannage et confidentialité", "Troubleshooting and privacy"),
         ("Les cas courants et ce que mMTP conserve.", "Common cases and what mMTP keeps."),
         "repair.jpg", ("Aide", "Help"))
d.add(title(("Aide", "Help"), ("Si quelque chose coince", "If something is stuck")) +
      table((["Problème", "Que faire"], ["Problem", "What to do"]),
            [(["Interface USB occupée", "Fermez Transfert d'images ou tout autre logiciel MTP, puis Réessayer."], ["USB interface busy", "Close Image Capture or any other MTP software, then Retry."]),
             (["Autorisation requise", "Déverrouillez l'appareil et choisissez Transfert de fichiers, pas « Charge uniquement »."], ["Authorization required", "Unlock the device and pick File Transfer, not charging only."]),
             (["Appareil absent", "Essayez un autre câble ou un autre port, puis Actualiser USB."], ["Device missing", "Try another cable or port, then Refresh USB."]),
             (["Volume qui ne répond plus", "Éjectez-le, ou redémarrez le pont."], ["Volume not responding", "Eject it, or restart the bridge."])]) +
      h3(("Confidentialité", "Privacy")) +
      bullets([("Aucun compte et aucune statistique d'usage. La seule connexion à Internet est la mise à jour sur GitHub.",
                "No account and no usage statistics. The only Internet connection is the update check on GitHub."),
               ("Les réglages sont dans ~/Library/Application Support/mMTP.", "Settings are stored in ~/Library/Application Support/mMTP.")]),
      ("Aide", "Help"))
d.add(title(("mMTP", "mMTP"), ("Licence et soutien", "License and support")) +
      identity("mMTP fait partie du DESKTOP MAC TOOLKIT.", "mMTP is part of the DESKTOP MAC TOOLKIT.") +
      text("Licence MIT, en l'état et sans garantie. Code source : github.com/starbudweiser/mMTP.",
           "MIT license, as is and without warranty. Source code: github.com/starbudweiser/mMTP.") +
      note(("<b>♥ Soutenir le projet</b> (facultatif) : github.com/sponsors/starbudweiser.",
            "<b>♥ Support the project</b> (optional): github.com/sponsors/starbudweiser.")),
      ("Licence", "License"))
