# Cahier des charges : migration de la plateforme de suivi logistique en haute disponibilité

## 1. Présentation

### 1.1 L'entreprise

**ACME Logistique** est une PME de transport et de logistique d'une centaine de salariés. Elle exploite trois entrepôts, une flotte de livraison et propose à ses clients professionnels un suivi de leurs colis. Son activité est quasi continue : les entrepôts fonctionnent en 2x8 et les livraisons ont lieu six jours sur sept.

### 1.2 L'application

ACME Logistique utilise une application web de suivi de colis, en trois tiers :

- **Front** : interface web (React) utilisée par les clients, le service client et les exploitants d'entrepôt.
- **API** : service REST (Node.js) qui expose les statuts de colis, les tournées et les scans.
- **Base de données** : PostgreSQL, qui stocke la position des colis.

Les scanners des entrepôts et les applications des chauffeurs envoient des événements en continu à l'API. Une indisponibilité bloque la préparation des commandes et les départs de tournées.

### 1.3 Problème à résoudre

L'application tourne aujourd'hui sur un unique serveur hébergé en interne, déployé à la main. Constat :

- une panne du serveur entraîne l'arrêt complet du service ;
- les mises en production sont manuelles ;
- aucune supervision : les pannes sont signalées par les utilisateurs ;
- les sauvegardes sont irrégulières et la restauration n'a jamais été testée ;
- aucun environnement de test fidèle à la production.

La direction demande une migration vers le cloud avec une haute disponibilité, un déploiement automatisé et une supervision.

## 2. Objectifs du projet

| Réf. | Objectif | Indicateur de réussite |
| --- | --- | --- |
| OBJ1 | Garantir la haute disponibilité | Disponibilité de 99,9 % par mois, sans point de défaillance unique |
| OBJ2 | Automatiser la création et le déploiement de l'infrastructure | Environnement complet opérationnel en moins de 45 minutes à partir d'un compte cloud vierge, sans action manuelle |
| OBJ3 | Automatiser les mises en production | Nouvelle version en production en moins de 10 minutes, sans interruption de service |
| OBJ4 | Sécuriser la plateforme | Aucun accès d'administration direct depuis Internet, aucune vulnérabilité critique non traitée, aucun secret en clair dans le code |
| OBJ5 | Protéger les données | Perte de données maximale de 5 minutes, reprise en 30 minutes au plus |
| OBJ6 | Superviser et mesurer | Indicateurs de disponibilité et de performance consultables, incident détecté en moins de 2 minutes |
| OBJ7 | Disposer d'environnements de test fidèles | Environnement de préproduction de même topologie que la production |

## 3. Périmètre

### 3.1 Inclus

- Conception et mise en place de l'infrastructure cloud (réseau, serveurs, stockage, noms de domaine, registre d'images).
- Plateforme d'exécution de conteneurs en haute disponibilité.
- Conteneurisation et déploiement de l'application de suivi.
- Chaînes d'automatisation pour l'infrastructure, la configuration des serveurs et l'application.
- Sécurité, sauvegarde et supervision.
- Environnements de test et de préproduction.

### 3.2 Exclus

- Développement fonctionnel de l'application (dans le cadre de cette VAE, une application de démonstration simplifiée est utilisée).

Ce cahier des charges décrit des besoins, des contraintes et des exigences. Les choix techniques sont justifiés dans un [dossier de conception](DESIGN.md) distinct.

Chaque besoin, contrainte ou exigence porte une référence unique : OBJ (objectif), BF (besoin fonctionnel), CT (contrainte), SLO (objectif de niveau de service), HA (haute disponibilité), SEC (sécurité), VOL (volumétrie).

## 4. Besoins fonctionnels

| Réf. | Besoin |
| --- | --- |
| BF1 | Créer l'infrastructure cloud de façon reproductible, à partir d'une description versionnée |
| BF2 | Créer et configurer les serveurs de manière automatisée et uniforme |
| BF3 | Exécuter l'application sous forme de conteneurs orchestrés, en plusieurs exemplaires répartis sur plusieurs zones de disponibilité |
| BF4 | Exposer l'application en HTTPS sur un nom de domaine, avec répartition de la charge |
| BF5 | Conserver les données de la base de façon persistante et répliquée |
| BF6 | Sauvegarder les données et pouvoir les restaurer |
| BF7 | Déployer automatiquement une nouvelle version : validation en préproduction, puis approbation avant la production |
| BF8 | Mesurer la disponibilité, la latence, le taux d'erreurs et l'usage des ressources |
| BF9 | Alerter l'équipe d'exploitation en cas d'incident |
| BF10 | Disposer d'un environnement de préproduction identique à la production |

## 5. Contraintes

| Réf. | Contrainte | Description |
| --- | --- | --- |
| CT1 | Hébergement | Cloud public, région européenne, pour la conformité RGPD. Les données de livraison contiennent des données personnelles (noms, adresses). |
| CT2 | Budget | Production permanente à moins de 500 € par mois. |
| CT3 | Délais | Dans le cadre de cette VAE, le délai de réalisation n'est pas estimé. |
| CT4 | Reproductibilité | Toute l'infrastructure et la configuration sont décrites sous forme de code versionné. Aucune configuration manuelle ne doit subsister. |
| CT5 | Disponibilité pour les utilisateurs | Maintenances sans coupure, bascules limitées à quelques secondes. |

## 6. Exigences techniques et non fonctionnelles

### 6.1 Objectifs de niveau de service

| Réf. | Indicateur | Objectif |
| --- | --- | --- |
| SLO1 | Disponibilité de l'application (mensuelle) | 99,9 % |
| SLO2 | Temps de réponse de l'API (95e centile) | inférieur à 500 ms |
| SLO3 | Délai de détection d'un incident | inférieur à 2 minutes |
| SLO4 | Perte de données maximale (RPO) | 5 minutes |
| SLO5 | Durée maximale de remise en service (RTO) | 30 minutes |

Ces objectifs tiennent à l'impact d'une indisponibilité décrit en 1.2 : préparation des commandes et départs de tournées bloqués. Les valeurs retenues sont arbitraires : dans le cadre de cette VAE, aucune partie métier n'est disponible pour les valider.

### 6.2 Exigences de haute disponibilité

| Réf. | Exigence | Lié à |
| --- | --- | --- |
| HA1 | Aucun point de défaillance unique à chaque niveau : accès, application, données, supervision. | SLO1 |
| HA2 | Résilience à la perte d'une zone de disponibilité : le service reste disponible, éventuellement avec une capacité réduite. | SLO1, SLO5 |
| HA3 | Au moins deux exemplaires de chaque composant applicatif, placés dans des zones de disponibilité différentes. | SLO1 |
| HA4 | Redémarrage automatique d'un composant défaillant, avec contrôle de l'état de santé de chaque exemplaire. | SLO1, SLO3 |
| HA5 | Ajustement automatique du nombre d'exemplaires de l'API selon la charge. | SLO2 |
| HA6 | Fonctions de gestion de la plateforme de conteneurs redondantes et réparties sur trois zones de disponibilité. | SLO1 |
| HA7 | Base de données répliquée sur trois instances dans trois zones, avec bascule automatique vers une réplique en cas de perte de l'instance principale, sans intervention manuelle. | SLO4, SLO5 |
| HA8 | Archivage continu des transactions de la base hors de la plateforme, pour permettre une restauration à un instant donné. | SLO4 |
| HA9 | Mises à jour et maintenances sans interruption de service, avec retour arrière automatique en cas d'échec. | CT5 |

### 6.3 Exigences de sécurité

| Réf. | Exigence |
| --- | --- |
| SEC1 | Aucun serveur directement accessible depuis Internet, hors le point d'entrée applicatif. |
| SEC2 | Administration uniquement par un accès dédié, restreint et tracé, avec authentification par clé. |
| SEC3 | Chiffrement en transit et au repos. |
| SEC4 | Moindre privilège pour les utilisateurs, les applications et les automatisations. |
| SEC5 | Secrets absents du code et de l'historique. |
| SEC6 | Journalisation des accès et des actions d'administration. |

### 6.4 Volumétrie à supporter

| Réf. | Élément | Valeur |
| --- | --- | --- |
| VOL1 | Utilisateurs simultanés en pointe | 200 |
| VOL2 | Requêtes par seconde en pointe | 50 |
| VOL3 | Volume de la base la première année | moins de 50 Go |
| VOL4 | Croissance prévue sur deux ans | multiplication par 2 |

Ces valeurs sont arbitraires : dans le cadre de cette VAE, aucune donnée réelle n'est disponible pour les valider.
