# Gyra — validation avant diffusion

Les essais Bluetooth synthétiques ne vérifient ni les réponses d’un contrôleur réel, ni l’exécution d’iOS en arrière-plan.

## Contrôles sur Mac

- Exécuter bash tools/test-ble.sh depuis la racine. Les tests de trajets vérifient aussi un ancien échantillon, une coupure de dix secondes et le masquage des positions.
- Générer le projet avec XcodeGen, puis compiler Gyra et les widgets dans Xcode. Vérifier la mise à jour depuis la version 100 sur une copie de données de test.

## Essais sur iPhone

1. Tester chaque roue séparément à l’arrêt. Relever modèle et firmware. Vérifier la reconnexion avec l’écran verrouillé et la déconnexion manuelle. Vérifier que la deuxième roue ne prend pas la place de la première pendant une connexion.
2. Sur V8 puis P6, comparer le compteur kilométrique et les mesures disponibles. Vérifier le phare de la V8. Tester volume et éclairage uniquement quand la commande est proposée pour la roue identifiée. Vérifier le retour réel de la roue. Aucune commande critique supplémentaire n’est activée par ce lot.
3. Choisir deux profils d’alertes, changer de roue puis revenir au premier profil. Vérifier les seuils locaux. Contrôler que la vue de conduite indique les données périmées et distingue le PWM estimé du PWM transmis.
4. En simulation, contrôler le plein écran, la fin de trajet, une brève interruption et une perte de liaison supérieure à 90 secondes. Vérifier la priorité de l’écran de chute sans déclencher d’envoi réel.
5. Ouvrir un ancien trajet et un nouveau. Comparer calendrier, durées et courbes. Découper un trajet et comparer le total avant et après. Les copies locales ne participent ni aux classements ni à la sauvegarde Gyra des originaux.
6. Sur un tracé fictif passant deux fois au domicile, inspecter GPX et CSV. Les coordonnées situées à moins de 250 mètres du départ, de l’arrivée et du domicile enregistré doivent être absentes. Le temps, le nom du trajet et les portions restantes peuvent rester identifiants. Le masquage concerne les exports et partages de tracés, pas les sauvegardes privées ni la position en direct.
7. Désactiver le partage de position avant de rejoindre une balade. Vérifier que l’option reste désactivée. Les alertes de secours disposent de leur propre mécanisme.
8. Dans le garage, importer une facture fictive, ajouter un entretien et préparer le PDF. Vérifier que les notes et les documents restent hors du résumé. Le carnet et les pièces jointes sont locaux. Les anciens relevés de batterie sans identifiant de roue restent en base et sont exclus des graphiques par roue.

Les textes ajoutés sont principalement en français. L’affichage de l’activité en direct ne constitue pas une application watchOS autonome.

## Journal des commandes et diagnostic

Dans Garage, ouvrir « Vérifier les commandes » après un essai à l’arrêt. Chaque ligne distingue la réponse du contrôleur et l’effet constaté manuellement. Tester aussi un retour absent et une déconnexion. Les 50 derniers essais restent en mémoire, toutes roues confondues. Le bilan partagé filtre la roue sélectionnée et exclut le nom Bluetooth, les identifiants de connexion, les trames et la position.

La capture de 30 secondes fonctionne sans compte. Vérifier l’annulation, la perte de connexion, la sauvegarde dans Fichiers et la relecture dans l’atelier. L’envoi à Gyrocare nécessite une action distincte avec confirmation. Un fichier brut peut contenir des identifiants. Garder les captures privées.

## Nouvelle série de contrôles iPhone

- Depuis Garage ou Conduite, ouvrir les réglages de la roue. Confirmer que le panneau de commandes disparaît si la vitesse devient non nulle, si la liaison devient périmée ou si la roue change. Vérifier les écarts par pack et le retrait des informations après 60 secondes sans actualisation.
- Tester les quatre raccourcis, le mode nuit et les vibrations dans Compteur. Vérifier la lisibilité en paysage et avec Réduire les animations. Dans Sécurité, essayer la simulation locale de dix secondes. Elle ne déclenche aucun SOS.
- Pour chaque roue, comparer une charge réellement observée et le compteur de coût. Les sessions locales sont limitées aux 2 000 dernières, regroupées par date de début avec le tarif initial. La charge est déduite du courant à l’arrêt. Aucune mesure n’est intégrée à travers une coupure de plus de cinq secondes.
- Activer la surveillance à l’arrêt. Vérifier le désarmement après une interruption BLE. La détection repose sur la vitesse transmise par la roue. Le portage sans rotation, l’extinction et les arrêts d’exécution d’iOS limitent cette fonction.
- Sur la carte, chercher une destination en ligne. Vérifier le résultat avant de suivre les instructions piétonnes. Enregistrer le tracé, passer hors réseau, rouvrir le parcours et vérifier les annonces et le schéma. Les écarts ne provoquent pas de recalcul local.
- Dans la couche Hors ligne, importer un fichier MBTiles raster TMS de confiance de 256 pixels par tuile, couvrant la zone du test. Contrôler le zoom, le tracé et le marqueur GPS. Les cartes vectorielles et le téléchargement automatique de régions ne sont pas inclus.
- Vérifier le coût, la durée et les données manquantes d’un trajet, puis exporter une courte vidéo. Vérifier le masquage du départ, de l’arrivée et du domicile sur le schéma. Tester l’annulation du rendu.
- Les nouveaux tests Swift couvrent aussi les packs indépendants, les sessions de charge et le mouvement. Leur exécution et la compilation sont différées.

## Retour du contrôleur et comparaison de captures

1. Dans Garage, enregistrer une capture JSON puis la sauvegarder dans Fichiers. Refaire une seconde capture sur la même roue après un réglage non critique, par exemple le phare.
2. Choisir « Comparer deux captures Bluetooth ». Les dernières valeurs reçues peuvent provenir de moments différents. Le nom Bluetooth, à lui seul, ne prouve pas l’identité physique de la roue. Une version absente empêche le calcul automatique des différences.
3. Vérifier les deux relevés séparément si le contrôleur ne transmet pas son firmware. Les captures restent sur l’appareil, sauf partage explicite.
4. Le test de retour doit couvrir la réponse du contrôleur avant et après le retour de l’écriture GATT, un défaut, une perte d’abonnement, un changement de roue et une expiration. Aucune validation ne doit être déduite du seul succès GATT.

Les fichiers docs/synthetic/comparison/V8-avant.json et V8-apres.json sont des simulations sans commandes sortantes. Le résultat attendu comporte trois différences, le phare et les LED passent à l’état actif et le volume passe de 60 à 65 %. Ils ne prouvent pas le fonctionnement sur le matériel.
