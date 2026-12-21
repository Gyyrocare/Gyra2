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

## Journal de roue indépendant

Trajets → Journal de roue CSV permet de conserver des mesures même à l’arrêt. Choisir le mode manuel, le lancement à la prochaine connexion ou la détection de charge. Le mode charge requiert cinq secondes de courant de charge mesuré. Il ferme le fichier après trente secondes sans charge constatées dans les données reçues. Une déconnexion clôt le fichier. Un arrêt manuel suspend l’automatisme jusqu’à la prochaine connexion.

L’intervalle choisi (0,2, 1, 5 ou 10 secondes) est un minimum. La cadence dépend des trames reçues. Les 17 colonnes contiennent l’heure UTC en secondes Unix, la vitesse, les tensions, le courant et son indicateur d’estimation, la puissance, le PWM mesuré, les températures, le niveau de batterie, l’autonomie, les données de cellules, l’état de charge, la série et la capacité nominale. Les coordonnées et l’identifiant Bluetooth sont exclus. Les horaires restent visibles. Le journal de mesures ne lit pas la mémoire des erreurs du constructeur.

Les fichiers sont locaux, exclus de la sauvegarde, limités à 100 000 mesures chacun. À 50 fichiers, le démarrage est bloqué jusqu’à suppression manuelle. Partager le fichier terminé depuis la liste. Glisser sur la ligne pour le supprimer. La fermeture forcée peut perdre les dernières mesures en attente d’écriture.

## Alertes et annonces

Garage → Batterie → Alertes de conduite permet d’ajouter deux paliers au premier seuil de vitesse sur batterie faible. Le premier reste indépendant. Si les deux paliers supplémentaires sont actifs, Gyra retient la vitesse la plus basse des deux. Les alertes de tension utilisent les volts du pack entier. Elles demandent deux secondes de mesures consécutives, avec réarmement après un retour de 0,5 V au-delà du seuil. Les champs sont initialement désactivés et ne changent aucune commande de la roue.

Dans les options vocales, les informations sur l’iPhone, l’heure, la pointe de vitesse, le courant, la température du contrôleur, le bilan net, la température extérieure et l’estimation à destination sont facultatives. La notification de batterie faible de l’iPhone utilise un seuil séparé, contrôlé pendant la réception des mesures.

Dans l’assistant de charge, un rappel peut être programmé de 15 minutes à 24 heures par roue. Il utilise les notifications iOS. Il ne pilote ni la prise ni le chargeur et reste programmé après une déconnexion.

## Périmètre

Les fonctions liées à du matériel externe (prise pilotée, radar, capteur de pression ou lunettes) et la récupération des journaux propriétaires nécessitent des interfaces compatibles vérifiées. Ces ajouts ne changent ni les commandes de sécurité du contrôleur ni le micrologiciel.
