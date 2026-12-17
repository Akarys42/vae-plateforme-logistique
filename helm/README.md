# Helm

| Dossier | Contenu | Déploiement |
| --- | --- | --- |
| [`platform/`](platform/README.md) | Composants du cluster (phases 3 et 7) : espaces de noms, sécurité, Ingress, certificats, stockage, Sealed Secrets, opérateur PostgreSQL, supervision ; décrits dans un fichier helmfile | `make platform`, pipeline platform |
| `logistics/` | Chart de l'application (ce document) | `make app-deploy`, pipeline app |

# Chart Helm `logistics` (phases 4, 5 et 7)

Déploie l'application dans l'espace de noms `app` : front, API, cluster PostgreSQL
CloudNativePG, Ingress HTTPS et secrets scellés. Le socle (espaces de noms, comptes de
service, NetworkPolicies, contrôleurs) est installé avant par [`platform/`](platform/README.md) :
le chart ne crée que des objets de l'application, ceux que le compte `app-deployer` du
pipeline a le droit de gérer.

| Exigence | Mise en œuvre |
| --- | --- |
| HA3 | 2 exemplaires minimum par composant, contraintes de répartition : au plus 1 d'écart entre zones (bloquant), puis entre nœuds (préférence) |
| HA4 | Sondes de démarrage, de vivacité (processus) et de disponibilité (processus et base) ; limites de processeur et de mémoire |
| HA5 | Autoscaler de l'API de 2 à 6 exemplaires à 70 % du processeur demandé (mesures de metrics-server) |
| HA9 | PodDisruptionBudget (1 exemplaire minimum), mise à jour progressive `maxUnavailable: 0`, arrêt propre, retour arrière automatique (`--rollback-on-failure`) |
| HA7, BF5 | Cluster CloudNativePG de 3 instances, une par zone (anti-affinité obligatoire), volumes `gp3` chiffrés de 5 Go ; réplication synchrone en quorum (`ANY 1`), durabilité stricte |
| HA8, SLO4 | Archivage continu des WAL vers S3 par le plugin Barman Cloud, au plus 2 minutes après une écriture (`archive_timeout` ; rien n'est archivé quand la base est inactive) ; identifiants par le rôle IAM du nœud |
| BF6 | Sauvegarde de base quotidienne (`ScheduledBackup`, 02:00 UTC, la première dès la création), sur une réplique ; rétention 30 jours appliquée par le plugin |
| SLO5 | Reprise après sinistre par le chart (`database.recovery`) et restauration de test chronométrée (`make db-restore-test`) |
| SEC3, BF4 | Ingress unique : `/api/` vers l'API, le reste vers le front ; certificat Let's Encrypt ; connexion à la base en TLS vérifié |
| SEC4 | Pods conformes au niveau `restricted` : non root, système de fichiers en lecture seule, aucune capacité, pas de jeton d'API Kubernetes |
| SEC5 | Identifiants de la base, jetons d'écriture et d'administration en SealedSecrets |
| BF8 | ServiceMonitor de l'API et PodMonitor des instances PostgreSQL pour Prometheus, créés seulement si les CRD de l'opérateur Prometheus existent ([supervision](../docs/supervision.md)) |

## Fichiers

| Fichier | Contenu |
| --- | --- |
| `logistics/values.yaml` | Valeurs par défaut, commentées |
| `logistics/environments/<env>.yaml` | Nom d'hôte, émetteur de certificat, données de test |
| `logistics/environments/<env>.secrets.yaml` | Secrets chiffrés par `make app-seal` : commités, lisibles seulement par le contrôleur de l'environnement |
| `logistics/ci-values.yaml` | Valeurs factices pour le rendu sans cluster (`make app-lint`, pipeline) |

Le registre et le compartiment des sauvegardes (qui contiennent le numéro du compte AWS)
et l'étiquette des images (commit Git) sont passés au déploiement, jamais commités.

## Secrets

Les valeurs en clair sont dans Ansible Vault (`vault_app_database_password`,
`vault_app_api_write_token`, `vault_app_api_admin_token`, créés par `make vault-init`).
Les jetons d'écriture et d'administration s'affichent avec `make app-tokens ENV=<env>`. `make app-seal ENV=<env>` les
chiffre hors ligne avec le certificat public Sealed Secrets de l'environnement, lui aussi
dans le coffre, en portée stricte : un SealedSecret ne peut devenir qu'un Secret de ce nom,
dans `app`. Chaque exécution produit un chiffré différent pour les mêmes valeurs.

## Déployer en préproduction

Outils du poste : Docker, Helm 4, kubectl, AWS CLI ; kubeconform en option. `kubeseal` et
Trivy tournent dans leurs images Docker s'ils ne sont pas installés.

```sh
make vault-init ENV=preprod        # ajoute les secrets de l'application au coffre
make app-seal ENV=preprod          # écrit environments/preprod.secrets.yaml (à commiter)
make app-build app-scan            # images et analyse Trivy
git commit … && make app-build app-push   # seules les images d'un commit propre partent vers ECR
make tunnel ENV=preprod            # dans un autre terminal
make app-deploy ENV=preprod        # Helm 4, attend que tout soit prêt, sinon revient en arrière
make app-check ENV=preprod         # preuves de la phase 4
```

La première installation crée aussi la base : compter quelques minutes. L'émetteur
Let's Encrypt de test est utilisé par défaut en préproduction (environnement recréé à
chaque session, limite de 5 certificats par semaine) ; pour la capture du navigateur :
`make app-deploy ENV=preprod ISSUER=letsencrypt-production`.

`helm uninstall` garde le cluster PostgreSQL (`helm.sh/resource-policy: keep`) ; en fin de
session, `make down` détruit tout, volumes compris.

## Données (phase 5)

| Commande | Effet |
| --- | --- |
| `make db-check ENV=preprod` | Preuves : instances et zones, réplication synchrone et retard, archivage, sauvegardes, contenu du compartiment, instantanés EBS |
| `make db-backup ENV=preprod` | Sauvegarde de base immédiate vers S3 |
| `make db-snapshot ENV=preprod` | Instantané EBS immédiat des volumes de la base |
| `make db-restore-test ENV=preprod` | Restauration à un instant donné, chronométrée, dans l'espace `restore` (`KEEP=true` pour la garder) |

Après le passage à la phase 5 sur un environnement existant, il faut d'abord relancer
l'installation des composants du cluster (plugin Barman Cloud, espace `restore`,
NetworkPolicies, droits du pipeline), puis redéployer :

```sh
make platform ENV=preprod
make app-deploy ENV=preprod      # les instances redémarrent une à une avec le sidecar de sauvegarde
make db-check ENV=preprod        # la première sauvegarde part dès le déploiement
```

L'opérateur refuse d'archiver dans un dossier S3 qui contient déjà les WAL d'un autre
cluster du même nom. C'est le cas si le cluster est supprimé puis recréé sans `make down`
(qui vide le compartiment). La procédure complète, avec la reprise après sinistre, est
dans [docs/restauration.md](../docs/restauration.md).

