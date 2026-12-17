# Sauvegarde et restauration de la base de données (phase 5)

La base PostgreSQL est protégée à trois niveaux. La réplication synchrone couvre la perte
d'une instance ou d'une zone sans aucune perte de transaction. L'archive S3 (WAL et
sauvegardes de base) permet de revenir à n'importe quel instant des 30 derniers jours. Les
instantanés EBS sont une seconde protection, indépendante de PostgreSQL.

| Protection | Mécanisme | Fréquence | Objectif | Exigence |
| --- | --- | --- | --- | --- |
| Réplication | 3 instances dans 3 zones, validation synchrone sur au moins une réplique (`ANY 1`), bascule automatique | Continue | Aucune transaction validée perdue, bascule en quelques secondes | BF5, HA7 |
| Journaux de transactions | Plugin Barman Cloud, WAL compressés vers `s3://<compartiment>/database/<cluster>/wals/` | Chaque segment plein, au plus toutes les 2 minutes | Perte de moins de 5 minutes si les 3 zones disparaissent | HA8, SLO4 |
| Sauvegarde de base | `ScheduledBackup` sur une réplique, vers `…/base/` | Quotidienne à 02:00 UTC, et dès la création du cluster | Point de départ de toute restauration, 30 jours conservés | BF6, HA8 |
| Instantanés EBS | Politique Data Lifecycle Manager sur les volumes étiquetés `Snapshot=daily` | Quotidienne à 02:00 UTC, 7 conservés ; `make db-snapshot` à la demande | Seconde protection, indépendante de PostgreSQL | BF6 |

Le compartiment est chiffré (SSE-S3), versionné et n'accepte que le HTTPS. Les instances y
écrivent avec le rôle IAM des nœuds, limité à ce compartiment : aucune clé d'accès n'existe.
Il est détruit par `make down` avec le reste de l'environnement, puisque les données de test
sont rechargées à chaque création.

## Vérifier l'état (`make db-check`)

```sh
make tunnel ENV=preprod            # dans un autre terminal
make db-check ENV=preprod          # sortie dans .logs/db-check-preprod-<date>.log
```

Le script affiche et contrôle :

- les 3 instances, leur rôle, leur nœud et leur zone ;
- `synchronous_standby_names` (`ANY 1 (…)`) et, depuis le primaire, l'état de chaque
  réplique (`streaming`, `quorum`) et son retard en octets ;
- l'état de l'archivage (`ContinuousArchiving`), le dernier WAL archivé et son âge ;
- les sauvegardes de base terminées et le contenu du compartiment ;
- la politique d'instantanés EBS, les volumes couverts et les instantanés existants.

## Test de restauration à un instant donné (`make db-restore-test`)

Le test restaure la base de l'application dans l'espace de noms `restore`, isolé : aucun
pod ne peut joindre la copie restaurée, qui ne peut pas joindre la base de l'application.
Il ne modifie aucune table de l'application.

```sh
make db-backup ENV=preprod         # seulement si aucune sauvegarde de base n'est terminée
make db-restore-test ENV=preprod   # KEEP=true pour garder la copie et l'examiner
```

Déroulé :

1. Le script écrit un repère `before-<exécution>` dans `ops.restore_markers`, une table à
   part, note l'instant T et le nombre de colis et d'événements, puis écrit un repère
   `after-<exécution>`.
2. Il ferme le segment WAL en cours (`pg_switch_wal()`) et mesure le temps de son
   archivage dans S3 : c'est la perte maximale observée (RPO, objectif 5 minutes).
3. Il crée le cluster `logistics-db-restore` dans `restore`, restauré depuis S3 jusqu'à T,
   et chronomètre le temps jusqu'à ce qu'il soit prêt (RTO, objectif 30 minutes).
4. Il vérifie que la copie contient le premier repère et pas le second, et le même nombre
   de colis et d'événements que la source à l'instant T.
5. Il supprime la copie et son volume, sauf avec `KEEP=true`.

La sortie est gardée dans `.logs/db-restore-test-<env>-<date>.log`. Les lignes `Summary`
et `OK`/`FAIL` en sont la preuve.

Limite à noter dans le dossier : la base de démonstration pèse quelques mégaoctets. La durée
mesurée est surtout celle de la création du pod et du volume ; elle croîtrait avec le volume
de données (50 Go prévus la première année, VOL3).

## Reprise après sinistre (procédure d'exploitation)

| Situation | Action |
| --- | --- |
| Perte du primaire, d'un nœud ou d'une zone | Aucune : l'opérateur promeut une réplique synchrone en quelques secondes, sans perte. Vérifier avec `make db-check`. |
| Erreur logique (suppression ou mise à jour erronée) | Revenir à l'instant qui précède l'erreur : procédure ci-dessous avec `targetTime`. |
| Perte du cluster entier (volumes compris) | Restaurer jusqu'au dernier WAL archivé : procédure ci-dessous sans `targetTime`. |

Procédure, en remplaçant `prod` par l'environnement concerné. Le tunnel doit être ouvert.
Noter l'heure de début : la durée jusqu'au retour du service est le RTO réel.

1. **Arrêter les écritures** : `kubectl -n app scale deployment api --replicas=0`.
   L'autoscaler ne relance pas un déploiement à zéro.
2. **Supprimer le cluster en panne** : `kubectl -n app delete cluster logistics-db`. Les
   sauvegardes restent dans S3.
3. **Déclarer la restauration** dans `helm/logistics/environments/prod.yaml`, puis commiter.
   Le nouveau cluster archive dans un autre dossier, car l'opérateur refuse d'écrire dans
   celui dont il restaure :

   ```yaml
   database:
     backup:
       serverName: logistics-db-2          # nouveau dossier d'archive
     recovery:
       enabled: true
       sourceServerName: logistics-db      # dossier du cluster perdu
       targetTime: "2026-12-13T14:05:00Z"  # UTC ; vide : dernier WAL archivé
   ```

4. **Déployer sans migrations ni données de test**, le schéma étant dans la sauvegarde :

   ```sh
   make app-deploy ENV=prod HELM_ARGS="--set migrations.enabled=false --set seed.enabled=false"
   ```

5. **Relancer l'API** une fois le cluster prêt (`kubectl -n app get cluster logistics-db`) :
   `kubectl -n app scale deployment api --replicas=2`. Les nouveaux pods lisent la nouvelle
   autorité de certification de la base.
6. **Contrôler** avec `make db-check ENV=prod` et `make app-check ENV=prod`. Une sauvegarde de
   base du nouveau cluster part dès sa création.

Ces valeurs restent dans le fichier d'environnement : la section `bootstrap` n'est lue qu'à
la création du cluster, et les déploiements suivants ne la modifient pas. Pour une
restauration suivante, passer à `logistics-db-3` en restaurant depuis `logistics-db-2`.

Après un `make down`, le compartiment est vide : retirer ces valeurs avant le `make up`
suivant, sinon le nouveau cluster chercherait une sauvegarde qui n'existe plus.
