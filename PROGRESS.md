# Gyra • Vérification des réglages

- L’analyse hors connexion applique les variantes reconnues par Gyra pour les séries NOSFET 501 à 504 et LeaperKim 3 à 10. Les deux parties d’une commande double doivent correspondre.
- Les références d’inclinaison LeaperKim sont séparées par appareil et firmware. Les références NOSFET existantes restent utilisables. Deux mesures concordantes à l’arrêt sont requises.
- Le garage conserve la date, le modèle et le type de version. Les anciennes références restent visibles sans comparaison automatique.
- Cinq tests Python réussis sur données synthétiques. Syntaxe des cinq fichiers Swift vérifiée. Aucune compilation iOS ni exécution des tests Swift. Aucun essai physique.
- Blocage Xeno 504005. Aucune trace exploitable de la modification officielle avec relecture dans les fichiers fournis. L’écriture reste désactivée. Le firmware reste installé par le constructeur.

## Retour sur le blocage Xeno 504005

Recherche de journaux Bluetooth dans les téléchargements et les sorties locales, puis dans les archives NOSFET Android 2.0, Nouveau dossier et EUC. Aucun fichier de capture HCI ou PCAP identifiable par son nom. Les essais synthétiques vérifient le lecteur de traces. Pour valider le réglage, il manque une observation réelle sur ce firmware avec la valeur initiale, la commande officielle et deux relectures concordantes à l’arrêt. Aucune commande envoyée.

## BMS et comparaison des packs

- Inclinaison Xeno reportée aux essais physiques à la demande du propriétaire.
- Graphiques des cellules par pack avec repérage de tous les minima. Échelle commune pour des packs de même taille dont les relevés sont espacés de dix secondes au maximum. Cette fenêtre reprend celle de la comparaison NOSFET.
- Les packs qui transmettent seulement un état, des cycles ou des températures restent visibles. Les mesures KingSong figurent dans les réglages. Le BMS NOSFET reste sous Batterie et alimentation pour éviter le doublon.
- Vérification syntaxique des cinq fichiers Swift réussie. Six assertions ajoutées au banc Swift pour les relevés décalés, incomplets et expirés. Exécution du banc et contrôle visuel iOS en attente, aucun compilateur Swift local.

## Prévision de batterie à destination

Le suivi repart de zéro pour chaque itinéraire. Après 1 km mesuré avec au moins 90 % de couverture, la surconsommation augmente progressivement le coût prévu au kilomètre. La pondération atteint 75 % à 3 km afin de conserver une part du plan météo et relief. La récupération en descente ne réduit pas le coût prévu. Ces seuils sont des choix à évaluer en roulant. Les courants estimés restent exclus de cet ajustement.

Contrôles effectués sur la formule indépendante en Python, six scénarios et 3 050 combinaisons. Syntaxe des quatre fichiers Swift vérifiée. Six assertions Swift ajoutées, à exécuter avec le banc Swift. Aucun essai GPS réel.

## LeaperKim

Les recharges, le guidage et les vibrations ont été laissés de côté à la demande du propriétaire. Reprise marque par marque sur LeaperKim.

- Lecture sur trames avec CRC valide des séries 3 à 10 avec révision identifiée. L’état thermique de batterie reprend les codes constructeur 111 (normal) et 100, 101, 110 (élevé). Les autres codes sont ignorés.
- Affichage séparé de l’angle instantané et de l’inclinaison des pédales. Niveau de conduite continu limité aux codes matériel 0050, 0060 et 0070.
- Correspondances comparées à BtManager, ControlActivity, SecondPageFragment et UpgradeActivity de l’archive Leaperkim. Six fichiers vérifiés syntaxiquement. Les cinq tests Python des traces passent. Les nouveaux tests Swift et les essais sur roue restent à réaliser. Aucune nouvelle commande envoyée.

## KingSong

- Le phare en mode automatique propose deux boutons explicites pour passer en manuel. Réutilisation de la commande existante avec conservation du réglage vocal et contrôle de fraîcheur. Le retour en automatique reste dans les réglages.
- Le BMS conserve les numéros physiques des sondes malgré les mesures absentes. Conversion thermique recoupée avec les deux tableaux de l’application KingSong fournie (nc.java). Les écarts de tension et de charge nécessitent des mesures espacées de dix secondes au maximum.
- Vérification indépendante Python sur la capture synthétique S22 (0,20 V et 10 points) et les 64 combinaisons de présence des six sondes. Analyse syntaxique réussie sur six fichiers Swift. Tests Swift ajoutés mais non exécutés. Aucun essai Bluetooth physique ni publication.

## InMotion

- Détection commune pour le scan et le choix de la disposition des trames. Le séparateur de V12-S ne doit pas faire sélectionner la V12 classique. La V13 Pro conserve la télémétrie de la famille V13 sans hériter des commandes V13.
- Modèles comparés aux noms des ressources de l’archive InMotion Pro. La logique Flutter compilée ne permet pas de confirmer tous les formats de commande dans le Java fourni. Voir docs/INMOTION.md.
- Vérification indépendante en Python des motifs de noms extraits du Swift sur 528 variantes de 33 noms et 7 collisions. Syntaxe des cinq fichiers Swift vérifiée. Tests Swift enrichis, non exécutés. Aucun essai physique supplémentaire.

## Begode, Gotway et Extreme Bull

Les 96 profils du catalogue Gyra participent à la détection. Les noms de famille ambigus ouvrent une recherche de variantes dans la sélection de batterie. Aucun choix automatique entre deux tensions. Ajout des alias EXN et Plus, et de la lecture des unités et alarmes sur les pages modernes. La valeur 100 du relèvement est affichée comme désactivée.

Référence locale Begode 1.0.52, HomeSettingActivity et HexUtil. Vérifications indépendantes Python sur 480 noms, 10 cas sans sélection et 65 536 combinaisons de bits. Analyse syntaxique réussie sur six fichiers Swift. Tests Swift ajoutés, non exécutés. Aucun essai physique. La liste locale ne garantit pas la couverture de tous les modèles commercialisés.

## Ninebot ancien et VESC

- Ninebot 55 AA utilise désormais le temps enregistré en relecture. Une tension invalide annule la mesure en attente. Lecture manuelle accessible depuis les réglages sur canal compatible.
- VESC affiche la géométrie utilisée pour estimer vitesse et distance. Rejet des trames de tension non positive, du PWM hors plage et des distances absolues négatives. Aucun réglage constructeur écrit.
- Neuf cas de référence numériques vérifiés séparément en Python. Syntaxe des cinq fichiers Swift vérifiée. Six assertions Swift ajoutées, non exécutées. Essais sur roues en attente.

## 21 décembre 2026 — Mises à jour de Gyra

- Canal de test commun via Gyyrocare/Gyra2, publication des deux paquets et du manifeste dans la même version. Première installation manuelle pour quitter l’ancien canal. Contrôle SHA-256 avant ouverture. Sur iOS, signature externe de l’IPA. Sur Android, contrôle du paquet, de la version et du certificat avant installation.
- iOS, ventilation des charges entre mois et années, vibrations et alertes de réserve. Le premier essai sur Mac a échoué sur la fixture Aeon. Attente corrigée à 36S et tests Swift réussis au deuxième passage.
- Android, lecture Ninebot, validation VESC, télémétrie BMS et commandes de phare selon le protocole. Aucun réglage automatique de vitesse ou de pédales à la connexion. Les réglages non validés restent en lecture seule, y compris l’inclinaison Xeno 504005. Firmware via constructeur.
- Essais matériels à faire sur téléphone et roue, dont reconnexion, valeurs BMS et installation par-dessus une version antérieure.
- Version gyra-112 publiée sur https://github.com/Gyyrocare/Gyra2/releases/tag/gyra-112 après succès du run 50892651253 et des 21 tests Android. Certificat APK identique au 105. Manifeste latest et deux téléchargements publics revérifiés sans authentification, empreintes et fichiers identiques aux originaux. Pour chaque future compilation destinée aux tests, publier le lot via work/publish_test_build.py puis contrôler via work/verify_gyra_release.py.
