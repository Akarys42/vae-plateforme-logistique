# Sauvegarde manquante (`DatabaseBackupMissing`, critique)

**Signification** : la dernière sauvegarde de base réussie vers S3 date de plus de 24 heures,
ou aucune n'est connue du plugin Barman Cloud (HA8, SLO4). L'archivage des WAL peut
fonctionner encore, mais une restauration repartirait d'une sauvegarde trop ancienne, ou
serait impossible.

**Impact** : aucun pour les utilisateurs. Le risque porte sur la reprise après sinistre
(RTO de 30 minutes, RPO de 5 minutes).

## Diagnostic

1. `kubectl -n app get backups` et `kubectl -n app get scheduledbackup` : dernière
   sauvegarde, sa phase (`completed`, `failed`) et son message d'erreur
   (`kubectl -n app describe backup <nom>`).
2. `make db-check ENV=<env>` : état de l'archivage et contenu du compartiment.
3. Causes fréquentes :
   - accès S3 refusé : rôle IAM des nœuds ou NetworkPolicy `database` (sortie 443 et
     métadonnées 169.254.169.254) ;
   - plugin Barman Cloud arrêté : `kubectl -n cnpg-system get pods` ;
   - aucune réplique saine (sauvegarde demandée sur une réplique) : `kubectl -n app get cluster`.

## Rétablissement

1. Corriger la cause, puis lancer une sauvegarde : `make db-backup ENV=<env>` (attend la fin).
2. En cas de doute sur l'archive, prendre aussi un instantané EBS : `make db-snapshot ENV=<env>`.

## Vérification

`kubectl -n app get backups` montre une sauvegarde `completed` récente ; le panneau
« Dernière sauvegarde de base » du tableau « Base de données » repasse au vert et l'alerte
se résout dans les 30 minutes.
