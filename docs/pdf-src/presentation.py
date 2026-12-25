"""mMTP, document « Présentation » (FR | EN)."""
from socle_pdf import *

d = Doc("presentation", ("Présentation", "Overview"), "cover-presentation.jpg")
d.cover(("Voir le stockage d'une tablette ou d'un téléphone Android dans le Finder, par un câble USB.",
         "See an Android tablet or phone's storage in Finder, over a USB cable."))
d.toc()

d.opener("1", ("Pourquoi mMTP", "Why mMTP"),
         ("Android partage ses fichiers par le protocole MTP, que le Finder ne sait pas lire. mMTP fait le pont.",
          "Android shares its files over MTP, which Finder cannot read. mMTP bridges the two."),
         "plug.jpg", ("Présentation", "Overview"))
d.add(title(("Présentation", "Overview"), ("Ce que fait mMTP", "What mMTP does")) +
      cards([("Dans le Finder", "Le stockage interne et la carte SD apparaissent comme des volumes. Vous copiez, renommez, déplacez et supprimez vos fichiers comme sur un disque.",
              "In Finder", "Internal storage and SD card show up as volumes. You copy, rename, move and delete files as you would on a drive."),
             ("Rien à installer en plus", "Pas d'extension noyau, pas de macFUSE, pas de débogage USB ni d'application sur l'appareil. Il suffit de choisir « Transfert de fichiers » sur Android.",
              "Nothing else to install", "No kernel extension, no macFUSE, no USB debugging and no app on the device. You only pick “File transfer” on Android."),
             ("Tout reste sur le Mac", "Le pont entre l'appareil et le Finder n'écoute que sur 127.0.0.1 et demande un mot de passe tiré au hasard à chaque lancement.",
              "Everything stays on the Mac", "The bridge between the device and Finder only listens on 127.0.0.1 and asks for a password drawn at random on each launch."),
             ("Des réglages par appareil", "Montage automatique, ouverture du Finder et affichage des fichiers cachés se règlent appareil par appareil.",
              "Settings for each device", "Auto-mount, opening Finder and showing hidden files are set device by device.")]),
      ("Présentation", "Overview"))
d.add(title(("Fenêtre", "Window"), ("Un appareil monté", "A mounted device")) +
      shot("main", ("Les appareils à gauche, les volumes au centre, le comportement et l'activité en bas. Données de démonstration.",
                    "Devices on the left, volumes in the middle, behavior and activity below. Demo data."), width="100%"),
      ("Présentation", "Overview"))

d.opener("2", ("Comment ça marche", "How it works"),
         ("Brancher, autoriser, ouvrir le Finder.", "Plug in, allow, open Finder."),
         "folders.jpg", ("Fonctionnement", "How it works"), right=True)
d.add(title(("Fonctionnement", "How it works"), ("En trois étapes", "In three steps")) +
      steps([("<b>Brancher l'appareil</b> en USB et déverrouiller son écran.", "<b>Plug the device in</b> over USB and unlock its screen."),
             ("<b>Choisir « Transfert de fichiers (MTP) »</b> dans la notification USB d'Android.", "<b>Pick “File Transfer (MTP)”</b> in Android's USB notification."),
             ("<b>Travailler dans le Finder.</b> Les volumes se montent tout seuls, puis vous les éjectez depuis mMTP avant de débrancher.",
              "<b>Work in Finder.</b> Volumes mount on their own; eject them from mMTP before unplugging.")]) +
      note(("Sous le capot, mMTP parle MTP à l'appareil et présente chaque volume au Finder comme un partage WebDAV local.",
            "Under the hood, mMTP speaks MTP to the device and presents each volume to Finder as a local WebDAV share.")),
      ("Fonctionnement", "How it works"))

d.opener("3", ("En bref", "At a glance"),
         ("Fiche technique et limites à connaître.", "Specifications and limits worth knowing."),
         "settings.jpg", ("En bref", "At a glance"))
d.add(title(("En bref", "At a glance"), ("Fiche technique", "Facts and limits")) +
      table((["Sujet", "Détail"], ["Topic", "Detail"]),
            [(["Version", "1.0.2 · licence MIT"], ["Version", "1.0.2 · MIT license"]),
             (["Système", "macOS 14 ou plus · Apple Silicon"], ["System", "macOS 14 or later · Apple Silicon"]),
             (["Langues", "français, anglais, espagnol, italien"], ["Languages", "French, English, Spanish, Italian"]),
             (["Apparence", "sombre, clair sable ou automatique"], ["Appearance", "dark, sand light or automatic"]),
             (["Présence", "Dock, barre de menus ou les deux"], ["Presence", "Dock, menu bar or both"])]) +
      h3(("Les limites", "Limits")) +
      bullets([("Un fichier dépassant environ 4 Go ne passe pas.", "A file larger than about 4 GB does not go through."),
               ("Chaque fichier transite par la mémoire du Mac : un gros fichier en occupe autant.", "Each file passes through the Mac's memory: a large one takes that much of it."),
               ("Il n'y a pas de corbeille sur l'appareil.", "The device has no Trash."),
               ("Il faut un câble : mMTP ne fonctionne pas en Wi-Fi.", "A cable is required: mMTP does not work over Wi-Fi.")]),
      ("En bref", "At a glance"))

d.chapter("4", ("Licence et soutien", "License and support"))
d.add(title(("Licence et soutien", "License and support"), ("Libre et gratuit", "Free and open source")) +
      identity("mMTP fait partie du DESKTOP MAC TOOLKIT.", "mMTP is part of the DESKTOP MAC TOOLKIT.") +
      text(["mMTP est publié sous <b>licence MIT</b>, en l'état et sans garantie. Le code source est sur <b>github.com/starbudweiser/mMTP</b>."],
           ["mMTP is released under the <b>MIT license</b>, as is and without warranty. Source code is at <b>github.com/starbudweiser/mMTP</b>."], tags=True) +
      note(("<b>♥ Soutenir le projet</b> est facultatif et ne débloque rien. Lien dans la fenêtre « À propos » : github.com/sponsors/starbudweiser.",
            "<b>♥ Supporting the project</b> is optional and unlocks nothing. The link is in the About window: github.com/sponsors/starbudweiser.")),
      ("Licence", "License"))
