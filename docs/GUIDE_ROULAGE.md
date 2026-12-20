# Gyra • Guide de roulage

## Avant le départ

Dans le Garage, vérifier le profil batterie et le nombre de Wh. Le catalogue et les conditions de détection sont dans [Profils batterie](BATTERY_PROFILES.md). La réserve est déduite des kilomètres estimés. Les réglages de comparaison de tension sont indépendants du calcul.

Dans les options vocales, choisir un intervalle de distance ou de temps en mouvement. Activer les informations souhaitées. Les mesures manquantes sont omises. Les réglages des annonces périodiques sont propres au téléphone.

## Enregistrement

Dans Trajets, lancer un trajet à la main ou laisser le démarrage automatique actif. La fin automatique à l’arrêt est réglable de 1 à 30 minutes ou désactivable. La valeur initiale est de 3 minutes. Une déconnexion de 90 secondes termine le trajet. Le mode manuel seul concerne le départ.

Pause suspend les points du trajet. La boîte noire, la détection des incidents, le compteur de session et les éventuels services de partage en direct restent indépendants. Pour suspendre le partage, utiliser le contrôle du service de partage. Reprendre crée un nouveau segment. Terminer manuellement conserve les trajets courts avec une distance positive.

## Après le trajet

Ouvrir Consommation par vitesse. Les barres indiquent la répartition du temps en mouvement. Les Wh/km sont le bilan net des mesures électriques disponibles dans chaque tranche. Un tiret indique une distance mesurée trop courte ou trop incomplète. Les chiffres GPS et roue portent sur les instants communs.

Le GPX et le CSV standard masquent les positions proches du départ, de l’arrivée et du domicile enregistré. Le CSV sans localisation retire aussi toutes les coordonnées, altitudes et vitesses GPS et utilise un nom de fichier sans date. Il conserve les temps relatifs et la télémétrie. Les nouveaux champs restent vides sur les anciens trajets sans mesures.

Dans les charges, sélectionner une date pour préparer le CSV annuel de la roue. Les dates du fichier sont en UTC. Les coûts sont calculés sur l’énergie mesurée côté batterie.

## Comparer les cellules

Dans Garage → Cellules, enregistrer un relevé à l’arrêt. Refaire la mesure à charge et température proches. Le dernier relevé est comparé à celui sélectionné. Une variation relative de +10 mV indique que la cellule a évolué de 10 mV de plus que la moyenne du pack. Seuls les packs de même numéro et de même taille sont comparés. Les douze derniers relevés restent locaux. Effacer l’historique de la roue si ses packs sont remplacés.

## Vérification sur appareil à prévoir

- Tester la V8 puis la P6, contrôler l’identité et les Wh après chaque reconnexion.
- Enregistrer un court trajet, le mettre en pause à l’arrêt, reprendre puis terminer. Vérifier les segments et les données de relecture.
- Contrôler les CSV et la présence des mesures BMS sur une roue compatible.
- Vérifier les annonces au casque et la reprise après une brève coupure Bluetooth.
