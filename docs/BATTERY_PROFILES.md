# Profils batterie Gyra

Les séries S proviennent du rapprochement avec les tensions de charge EUC World 2.70.1 (sélection du chargeur et identifiants InMotion). Les Wh sont des capacités nominales indicatives, selon version. Un tiret demande une saisie dans le Garage. La tension affichée vaut S × 4,2 V. Ces valeurs servent à l’affichage et au calcul local, jamais à régler un chargeur.

| Famille | Modèle | Série | V pleine charge | Wh |
|---|---|---:|---:|---:|
| inmotion | E20 | 13S | 54.6 | — |
| inmotion | E20L | 13S | 54.6 | — |
| inmotion | V8 | 20S | 84.0 | 480 |
| inmotion | V8F | 20S | 84.0 | 518 |
| inmotion | V8S | 20S | 84.0 | 728 |
| inmotion | V9 | 20S | 84.0 | 750 |
| inmotion | V10 | 20S | 84.0 | 650 |
| inmotion | V10F | 20S | 84.0 | 960 |
| inmotion | V10S | 20S | 84.0 | — |
| inmotion | V10SF | 20S | 84.0 | — |
| inmotion | V10T | 20S | 84.0 | — |
| inmotion | V10FT | 20S | 84.0 | — |
| inmotion | V11 | 20S | 84.0 | 1500 |
| inmotion | V11Y | 20S | 84.0 | 1500 |
| inmotion | V12S | 20S | 84.0 | 1440 |
| inmotion | V12 | 24S | 100.8 | 1750 |
| inmotion | V12 HT | 24S | 100.8 | 1750 |
| inmotion | V12 HS | 24S | 100.8 | 1750 |
| inmotion | V12 Pro | 24S | 100.8 | 1750 |
| inmotion | V13 | 30S | 126.0 | 3024 |
| inmotion | V13 Pro | 30S | 126.0 | — |
| inmotion | V14 | 32S | 134.4 | 2400 |
| inmotion | P6 | 56S | 235.2 | 4200 |
| inmotion | X1 | 56S | 235.2 | — |
| nosfet | Apex | 36S | 151.2 | 2700 |
| nosfet | Aeon | 36S | 151.2 | 1300 |
| nosfet | Aero | 30S | 126.0 | 1110 |
| nosfet | Xeno | 30S | 126.0 | 2200 |
| leaperkim | Sherman | 24S | 100.8 | — |
| leaperkim | Sherman Max | 24S | 100.8 | — |
| leaperkim | Abrams | 24S | 100.8 | — |
| leaperkim | Sherman S | 24S | 100.8 | — |
| leaperkim | Patton | 30S | 126.0 | 2220 |
| leaperkim | Patton S | 30S | 126.0 | 2220 |
| leaperkim | Lynx | 36S | 151.2 | 2700 |
| leaperkim | Lynx S | 36S | 151.2 | 2700 |
| leaperkim | Sherman L | 36S | 151.2 | 4000 |
| leaperkim | Oryx | 42S | 176.4 | 4700 |
| leaperkim | Sherman P | 42S | 176.4 | — |
| kingsong | 14S | 16S | 67.2 | — |
| kingsong | 14M | 16S | 67.2 | — |
| kingsong | 14D | 16S | 67.2 | — |
| kingsong | 16S | 16S | 67.2 | — |
| kingsong | 18S | 16S | 67.2 | — |
| kingsong | 16X | 20S | 84.0 | 1554 |
| kingsong | 18L | 20S | 84.0 | — |
| kingsong | 18XL | 20S | 84.0 | — |
| kingsong | S16 | 20S | 84.0 | — |
| kingsong | S18 | 20S | 84.0 | — |
| kingsong | S19 | 24S | 100.8 | — |
| kingsong | S20 | 30S | 126.0 | — |
| kingsong | S22 | 30S | 126.0 | — |
| kingsong | S22 Pro | 30S | 126.0 | — |
| kingsong | F18 | 36S | 151.2 | — |
| kingsong | F22 | 37S | 155.4 | — |
| kingsong | F22P | 42S | 176.4 | 3108 |
| gotway | EX30 | 32S | 134.4 | 3600 |
| gotway | Blitz | 32S | 134.4 | 2400 |

## Mode d’emploi

- Le profil est choisi à partir du nom Bluetooth reconnu puis précisé à la réception du modèle du contrôleur. Le surnom donné dans le Garage est conservé. Un profil de batterie ne garantit pas la disponibilité du protocole BLE pour la roue.
- Dans Garage → Batterie → Tension, sélectionner un profil si le nom est générique. Les valeurs d’un profil manuel remplacent la série et la capacité. Saisir ensuite les Wh d’une batterie modifiée. Une ancienne valeur de 2 400 Wh sans marqueur est interprétée comme la valeur par défaut historique. Si elle correspondait à une modification réelle, la saisir de nouveau.
- Une tension incompatible avec le profil demande une vérification. La tension instantanée ne suffit pas pour identifier une batterie partiellement déchargée. Le réglage Atelier est prioritaire tant qu’il est actif.
- L’autonomie commence à 20 Wh/km ou à la dernière consommation mesurée de cette roue. La moyenne glissante est actualisée après environ 500 m de mesures exploitables. Le courant déduit du PWM donne une projection provisoire, sans apprentissage durable de capacité. Réserve initiale de 5 % de la capacité totale. Le planificateur garde une alerte à 10 % minimum.
- Conduite → Session affiche les durées, distance et énergie depuis la connexion. Les interruptions de 2 secondes ou plus sont exclues. La récupération correspond au courant négatif en mouvement. Une remise à zéro est disponible à l’arrêt.
- Les annonces périodiques et les seuils locaux sont facultatifs. Les alertes de courant prolongé ne se déclenchent pas à partir du courant estimé. La jauge de comparaison n’a pas d’effet sur le calcul de charge.

## Contrôles restant sur iPhone

1. Vérifier V8, P6, puis V8 après reconnexion avec les valeurs figurant sur la batterie. Vérifier aussi un pack modifié en mode manuel.
2. Sur un trajet habituel, comparer la distance effective et les Wh/km au relevé de référence. Observer les phases de récupération puis la charge à l’arrêt.
3. Vérifier hors conduite l’affichage du modèle, la persistance du réglage et les annonces audio. Les scénarios de seuils et d’interruption sont à reproduire avec de la télémétrie synthétique.

## Sources complémentaires pour les capacités

- [InMotion V8 et V8F](https://www.myinmotion.com/products/electric-unicycle-inmotion-v8-v8f)
- [V8S](https://inmotionworld.com/collections/electric-unicycle/products/inmotion-v8s)
- [Manuel V10 et V10F](https://oss-am-cdn.inmotionworld.com/products/user-manual/V10%20electric%20unicycle.pdf.pdf#page=9)
- [V11Y](https://inmotionworld.com/products/inmotion-v11y)
- [V12](https://eu.inmotionworld.com/products/inmotion-v12)
- [V12S](https://inmotionworld.com/products/inmotion-v12s)
- [V14](https://eu.inmotionworld.com/products/inmotion-adventure-v14-50gb)
- [P6](https://inmotionworld.com/blogs/blog/inmotion-p6-the-world-s-fastest-electric-unicycle)
- [eWheels · nosfet aero 1 110wh](https://ewheels.com/products/nosfet-aero-1-110wh-battery-3-000w-motor)
- [eWheels · nosfet apex 2 700wh](https://ewheels.com/products/nosfet-apex-2-700wh-battery-3-200w-motor)
- [eWheels · nosfet xeno 2 200wh](https://ewheels.com/products/nosfet-xeno-2-200wh-battery-2-200w-motor-20-80-90-14-tire)
- [eWheels · veteran sherman l 4 000wh](https://ewheels.com/products/veteran-sherman-l-4-000wh-battery-3-200w-motor-8kw-peak)
- [eWheels · refurbished leaperkim lynx 2 700wh](https://ewheels.com/products/refurbished-leaperkim-lynx-2-700wh-battery-3-200w-motor-8kw-peak)
- [eWheels · new veteran patton s 2 220wh](https://ewheels.com/products/new-veteran-patton-s-2-220wh-battery-3-000w-motor-suspension)
- [eWheels · leaperkim lynx s 2 700wh](https://ewheels.com/products/leaperkim-lynx-s-2-700wh-battery-3-600w-motor)
- [eWheels · new veteran oryx 4 700wh](https://ewheels.com/products/new-veteran-oryx-4-700wh-battery-4-200w-motor-suspension)
- [eWheels · new king song 16x 1554wh](https://ewheels.com/products/new-king-song-16x-1554wh-battery-2000w-motor-3-wide-tire)
- [eWheels · king song f22 pro 3 108wh](https://ewheels.com/products/king-song-f22-pro-3-108wh-battery-5-500w-motor)
