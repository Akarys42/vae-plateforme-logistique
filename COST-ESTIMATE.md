# Chiffrage de l’infrastructure et respect du budget

## Synthèse

La production telle que conçue coûte **environ 548 € HT par mois** au tarif à la demande, soit 48 € au-dessus du plafond CT2 de 500 €. Avec une réservation d’un an sans paiement initial des sept instances EC2, elle descend à **environ 437 € HT par mois**, ce qui respecte CT2 avec 63 € de marge, sans changer l’architecture.

| Scénario | Coût mensuel (USD HT) | Coût mensuel (€ HT) | Écart au plafond de 500 € |
| --- | --- | --- | --- |
| Production, tarif à la demande | 595,75 | 548 | +48 € (dépasse) |
| Production, instances réservées 1 an sans paiement initial | 474,65 | 437 | −63 € (respecte) |
| Préproduction, si elle restait allumée en permanence | 514,25 | 473 | hors périmètre de CT2 |

## Exigence de coût du cahier des charges

La contrainte CT2 du [cahier des charges](REQUIREMENTS.md) fixe le seul chiffre de budget : « Production permanente à moins de 500 € par mois. » Elle ne vise que la production en fonctionnement continu.

- **Préproduction** : le cahier des charges n’en fixe pas le coût. OBJ7 et BF10 exigent seulement la même topologie que la production.
- **HT ou TTC** : CT2 ne le précise pas. Le chiffrage retient le hors taxes, puisque ACME Logistique, client fictif, récupère la TVA. Pour Ambre, particulière, AWS facture 20 % de TVA en plus.
- **Coût du projet VAE** : il n’est pas couvert par CT2.

## Hypothèses et méthode

Les prix sont ceux du catalogue public AWS pour la région Paris (eu-west-3), en vigueur au 1er décembre 2026 et publiés entre le 10 et le 14 décembre 2026. Ils sont lus dans l’API Price List d’AWS, en tarif à la demande Linux, et convertis au taux de la Banque de France du 7 décembre 2026 : 1 € = 1,0865 $.

- **Durée** : un mois = 730 heures.
- **Tailles** : celles du [dossier de conception](DESIGN.md) (section 3.2), et non les valeurs réduites du dépôt. Le dépôt sert seulement à lister les services AWS utilisés.
- **Préproduction** : même topologie et mêmes tailles que la production (OBJ7), avec une seule passerelle NAT, comme le prévoit le dossier de conception (section 3.1).

Le dossier de conception ne dimensionne pas certains postes. Les valeurs retenues sont prudentes :

| Poste | Hypothèse retenue |
| --- | --- |
| Volume système de chaque serveur | 30 Go gp3, soit 210 Go pour 7 serveurs |
| Stockage de Prometheus | 2 volumes de 20 Go gp3 |
| Sauvegardes S3 | 800 Go : base à 50 Go (plafond VOL3), sauvegardes compressées de moitié, 30 jours conservés, plus 50 Go de journaux |
| Instantanés EBS | 200 Go facturés (instantanés incrémentaux des 3 volumes de base) |
| Données traitées par les NAT | 50 Go par mois (images, mises à jour, S3) |
| Répartiteurs | 1 unité de capacité (LCU) par heure et par répartiteur, largement au-dessus des 50 requêtes par seconde de VOL2 |
| Trafic sortant vers Internet | moins de 100 Go par mois, donc gratuit |
| Registre ECR | 2 Go d’images |
| E-mails d’alerte (SES) | 1 000 par mois |

## Inventaire des ressources facturées

Chaque environnement compte 7 serveurs EC2, 2 répartiteurs, des passerelles NAT et 340 Go de volumes. Un socle commun, créé une seule fois (dossier `terraform/bootstrap`), reste en place entre les sessions.

| Ressource | Production | Préproduction | Durée de vie |
| --- | --- | --- | --- |
| Nœuds de gestion t3.medium | 3 | 3 | Environnement |
| Nœuds de travail t3.large | 3 | 3 | Environnement |
| Bastion t3.small | 1 | 1 | Environnement |
| Volumes EBS gp3 | 3 × 100 Go (base) + 7 × 30 Go (système) + 2 × 20 Go (supervision) | identique | Environnement |
| Passerelles NAT | 3, une par zone | 1 | Environnement |
| Network Load Balancer | 2 : public (443, 80) et interne (6443) | 2 | Environnement |
| Adresses IPv4 publiques | 7 : 3 NAT, 1 bastion, 3 répartiteur public | 5 | Environnement |
| Compartiment S3 des sauvegardes | 1 | 1 | Environnement |
| Instantanés EBS (DLM) | oui | oui | Survivent à la destruction |
| Compartiment S3 de l’état Terraform | 1, partagé | — | Permanent |
| Registre ECR | 1, partagé | — | Permanent |
| Zone DNS Route 53 | 1, partagée | — | Permanent |
| Cognito, SES, IAM, fédération OIDC | partagés | — | Permanent, sans coût fixe |

## Coût mensuel de la production

Au tarif à la demande, la production coûte 595,75 $ soit **548 € HT par mois**. Les serveurs EC2 en représentent 55 %, les trois passerelles NAT 18 %.

| Poste | Quantité | Prix unitaire (USD HT) | Mensuel (USD) | Mensuel (€) |
| --- | --- | --- | --- | --- |
| Nœuds de travail t3.large | 3 × 730 h | 0,0944 / h | 206,74 | 190,28 |
| Nœuds de gestion t3.medium | 3 × 730 h | 0,0472 / h | 103,37 | 95,14 |
| Passerelles NAT, heures | 3 × 730 h | 0,05 / h | 109,50 | 100,78 |
| Passerelles NAT, données | 50 Go | 0,05 / Go | 2,50 | 2,30 |
| Volumes EBS gp3 | 550 Go | 0,0928 / Go-mois | 51,04 | 46,98 |
| Network Load Balancer, heures | 2 × 730 h | 0,02646 / h | 38,63 | 35,55 |
| Network Load Balancer, capacité | 2 × 730 LCU-h | 0,0063 / LCU-h | 9,20 | 8,47 |
| Adresses IPv4 publiques | 7 × 730 h | 0,005 / h | 25,55 | 23,52 |
| Sauvegardes S3 (stockage et requêtes) | 800 Go | 0,024 / Go-mois | 20,20 | 18,59 |
| Bastion t3.small | 730 h | 0,0236 / h | 17,23 | 15,86 |
| Instantanés EBS | 200 Go | 0,053 / Go-mois | 10,60 | 9,76 |
| Socle partagé : zone Route 53, requêtes DNS, ECR, SES | — | voir section VAE | 1,20 | 1,10 |
| Cognito (MFA par application), CloudTrail (historique), trafic sortant | — | gratuits dans ces volumes | 0,00 | 0,00 |
| **Total à la demande** |  |  | **595,75** | **548,32** |

### Respect de CT2 par la réservation des instances

La production est permanente, ce qui justifie d’engager ses sept instances sur un an. La réservation standard d’un an sans paiement initial réduit EC2 de 327,34 $ à 206,23 $ par mois, soit 37 % d’économie.

| Instances | À la demande (USD / mois) | Réservées 1 an sans paiement initial (USD / mois) |
| --- | --- | --- |
| 3 × t3.large | 206,74 | 130,31 (0,0595 / h) |
| 3 × t3.medium | 103,37 | 65,04 (0,0297 / h) |
| 1 × t3.small | 17,23 | 10,88 (0,0149 / h) |
| **Total EC2** | **327,34** | **206,23** |

Avec cette réservation, la production coûte **474,65 $ soit 437 € HT par mois**, sous le plafond de 500 € avec 63 € de marge (13 %). Un Compute Savings Plan d’un an donne un résultat proche, avec plus de souplesse sur le type d’instance. Le respect de CT2 dépend donc de cet engagement : sans lui, la conception dépasse le budget de 48 €.

## Coût de la préproduction

Allumée en permanence, la préproduction coûterait 514,25 $ soit **473 € HT par mois** au tarif à la demande. Elle diffère de la production par deux postes seulement :

| Poste | Production (USD / mois) | Préproduction (USD / mois) |
| --- | --- | --- |
| Passerelles NAT, heures | 109,50 (3 NAT) | 36,50 (1 NAT) |
| Adresses IPv4 publiques | 25,55 (7 adresses) | 18,25 (5 adresses) |

Une préproduction permanente doublerait presque la dépense. Elle n’a pas à l’être : elle est recréée à la demande par `make up` puis détruite par `make down`, en moins de 45 minutes (OBJ2). Facturée à l’heure, elle coûte **0,66 $ soit 0,61 € HT par heure allumée**.

## Leviers et risques

La réservation des instances est le seul levier nécessaire pour respecter CT2. Les autres leviers restent en réserve si un risque se réalise.

| Levier | Économie (USD / mois) | Effet sur la conception |
| --- | --- | --- |
| Réservation 1 an sans paiement initial, ou Compute Savings Plan | 121 | Aucun : engagement financier seulement |
| Instances t3a (AMD) au lieu de t3 | 33 à la demande | Changement de famille d’instance, à justifier |
| Réservation 1 an avec paiement partiel | environ 10 de plus que sans paiement initial | Avance de trésorerie de 1 178 $ |

| Risque | Effet sur le coût | Parade |
| --- | --- | --- |
| Crédits processeur T3 en mode illimité : un nœud au-dessus de sa base consomme des crédits payants | 0,05 $ par vCPU-heure | Suivi de l’usage processeur dans Grafana ; mode standard ou t3.xlarge si la charge reste haute |
| Croissance de la base (VOL4 : ×2 sur deux ans) | Sauvegardes S3 jusqu’à 40 $ par mois la deuxième année | Marge de 63 € disponible ; rétention ajustable |
| Trafic sortant au-delà de 100 Go par mois | Facturé par Go au-delà de la franchise | Peu probable au volume VOL2 |
| Baisse de 10 % de l’euro face au dollar | +48 € par mois sur 474,65 $ | Marge de 63 € |
| Instantanés EBS conservés après `make down` (ils ne sont pas gérés par Terraform) | 0,053 $ par Go-mois | Signalés par `scripts/check-billable.sh`, à supprimer à la main |

Une alerte AWS Budgets à 490 $ par mois (environ 450 €) sur la production signalerait un dépassement avant la fin du mois.

## Sources

- [Cahier des charges](REQUIREMENTS.md), contrainte CT2.
- [Dossier de conception](DESIGN.md), sections 3.1 et 3.2.
- API Price List d’AWS, région eu-west-3 : [EC2](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonEC2/current/eu-west-3/index.csv) (instances, réservations, EBS, NAT, crédits T3), [VPC](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonVPC/current/eu-west-3/index.json) (IPv4 publiques), [Elastic Load Balancing](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AWSELB/current/eu-west-3/index.json), [S3](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonS3/current/eu-west-3/index.json), [ECR](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonECR/current/eu-west-3/index.json), [SES](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonSES/current/eu-west-3/index.json), [Route 53](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonRoute53/current/index.json).
- [Tarifs Amazon Cognito](https://aws.amazon.com/cognito/pricing/) : 10 000 utilisateurs actifs mensuels gratuits, MFA par application inclus.
- [Tarifs EC2 à la demande](https://aws.amazon.com/ec2/pricing/on-demand/) : 100 Go de trafic sortant gratuits par mois, crédits T3 à 0,05 $ par vCPU-heure.
- [Banque de France, parités du 7 décembre 2026](https://www.banque-france.fr/fr/statistiques/taux-et-cours/taux-de-change-parites-quotidiennes-2026-12-07) : 1 € = 1,0865 $.
- Dépôt `vae-plateforme-logistique` : liste des services (`terraform/`), journaux de sessions (`.logs/`).
