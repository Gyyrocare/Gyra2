# InMotion dans Gyra iOS

Le tableau décrit le code local. Seuls le phare et la communication de la V8 ainsi que l’odométrie de la P6 ont été signalés comme fonctionnels par le propriétaire dans une version précédente.

| Famille | Lecture prévue | Commandes disponibles sous conditions |
| --- | --- | --- |
| V8, V8F, V8S, V10, V10F, V10S, V10SF, V10T, V10FT | V1, statut et réglages selon les champs reçus | Phare, LED et volume si le contrôleur fournit une identité reconnue et un statut récent |
| V3, V5, V5F, V8N, L6, L8, R1, Glide | Nom reconnu, tentative de lecture V1 sur les services compatibles | Aucune identité spécifique validée pour ces variantes |
| V6, V9, X1, V11, V12, V12 HT, V12 HS, V12 Pro, V12S, V13 Pro | Télémétrie V2 selon la famille | Lecture seule |
| V11Y | Télémétrie et réglages V2 | Phare et feux de jour |
| V13, V14 | Télémétrie et réglages V2 | Phare, feux de jour et volume |
| P6 | Télémétrie, réglages et éclairage extérieur | Phare, feux de jour, volume et options extérieures selon la réponse |
| E20, E20L | Nom et profil batterie | Format des mesures à confirmer |

La reconnaissance du nom Bluetooth ne garantit pas la connexion. Les réglages de conduite et la mise à jour du firmware restent dans l’application constructeur. Les commandes dépendent du canal Bluetooth, de la fraîcheur des données et de l’état de la roue.
