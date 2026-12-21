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

## Diagnostic Bluetooth et événements

Garage → Diagnostic Bluetooth et événements affiche les mesures pour la roue sélectionnée. Le signal est affiché en dBm si iOS a fourni une mesure depuis moins de six secondes. La cadence, le nombre de trames décodées, les rejets et les erreurs de contrôle concernent la connexion actuelle.

Le journal local conserve les 150 derniers événements par roue. Il note le délai avant la première mesure, les silences de plus de trois secondes après une première mesure, les reprises et les codes d’erreur transmis par les protocoles compatibles. Une absence de code ne prouve pas l’absence de panne. Les données de vitesse, de tension et de signal associées à une interruption sont les dernières observations disponibles.

Les notifications de coupure et reprise sont facultatives et communes aux roues. Une déconnexion volontaire et un changement de roue ne déclenchent plus d’incident de perte de signal. Le rétablissement après une déconnexion imprévue est annoncé si les mesures reprennent sur la même roue dans les 90 secondes suivant le dernier échantillon.

Pour aider au diagnostic, choisir « Incidents uniquement » ou la liste complète puis préparer le JSON. Les horaires, mesures, codes et compteurs y figurent. Le fichier ne contient ni coordonnées, ni nom de roue, ni identifiant Bluetooth. Aucun envoi automatique. La suppression depuis cet écran ne concerne que le journal d’événements de la roue sélectionnée.

Pour un essai à l’arrêt sur V8 puis P6, vérifier le protocole et le délai de première mesure, déconnecter volontairement la roue puis vérifier le type d’événement. Reconnecter et vérifier que chaque roue conserve son historique.

## Reconnexion de plusieurs roues

Dans Garage → Reconnexion Bluetooth, activer les roues que Gyra peut rechercher automatiquement. Les anciennes fiches gardent leur réglage automatique par défaut. Une roue désactivée reste visible dans le sélecteur manuel. Modifier cette préférence pendant une connexion ne coupe pas la liaison en cours.

Si plusieurs roues sont autorisées, la première qui répond est retenue. Si iOS restaure plusieurs connexions déjà établies à la fois, Gyra privilégie celle utilisée le plus récemment parmi les roues autorisées. La connexion active ne bascule pas automatiquement vers une deuxième roue.

« Suspendre la recherche » arrête les demandes en attente pour la session. « Reprendre la recherche automatique » les réactive. Pour exclure une roue durablement, désactiver son interrupteur. Après une déconnexion manuelle, le journal CSV et le partage en direct sont arrêtés. Le trajet peut reprendre sur la même roue avant le délai de 90 secondes.

Pour les essais, autoriser la V8 seule, puis la P6 seule. Allumer les deux et contrôler que la roue exclue reste disponible en sélection manuelle. Réactiver les deux, essayer une reprise après coupure Bluetooth et vérifier le journal des événements. Refaire le test avec l’écran verrouillé. La reprise en arrière-plan dépend de l’exécution accordée par iOS.

## Compteur personnalisé

Dans la personnalisation du compteur, choisir une disposition commune ou activer une disposition propre à la roue affichée. Les 20 champs peuvent être ajoutés, retirés et déplacés. Trois préréglages sont disponibles, Conduite, Autonomie et Diagnostic. Désactiver la disposition individuelle rétablit la disposition commune. Les mesures absentes sont représentées par un tiret.

## Batterie et profils

Le catalogue comprend 152 profils de tension. 30 indiquent aussi une capacité nominale. Dans Garage → Batterie → Tension, rechercher le modèle, la série ou la tension. Vérifier la tension réelle et saisir les Wh de la batterie installée si la capacité manque. Un profil de tension ne garantit pas la prise en charge BLE ni les commandes du modèle.

La série Atelier est attachée à la roue. À la migration, une ancienne valeur globale est reprise pour la fiche sélectionnée si elle existe. Les autres roues gardent leurs propres valeurs. Un ancien pourcentage sans date ne sert plus au calcul hors connexion. Reconnecter chaque roue une fois pour obtenir un relevé daté.

## Carte et autonomie

La recherche sur la carte alimente le planificateur. Le suivi utilise la distance restante le long du tracé, avec estimation du détour vers une prise. Les conditions réelles de circulation, l’accès et la disponibilité de la prise doivent être vérifiés. Les informations de météo et de relief absentes sont indiquées.

Le mode « Calcul local uniquement » évite les appels réseau du calcul d’autonomie. Il utilise un tracé déjà disponible ou une distance à vol d’oiseau majorée de 25 %. Il ne désactive pas Internet dans les autres fonctions de Gyra. Pour consulter une carte hors connexion, importer une archive raster MBTiles 256 pixels et enregistrer le guidage à l’avance. Les contrôles Suivre et Vue globale permettent de revenir au GPS ou au tracé entier. Le menu de cette carte permet de charger le guidage enregistré ou de remplacer la carte.

Dans les options vocales, « Perte et reprise du GPS » est facultatif. En mouvement au-dessus de 5 km/h, Gyra signale une absence persistante de position récente. Deux secondes de données valides sont nécessaires pour confirmer le retour. Un arrêt seul ne donne pas lieu à une annonce de reprise.
