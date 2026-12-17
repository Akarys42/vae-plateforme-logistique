# vae-plateforme-logistique

Plateforme de suivi logistique migrée en haute disponibilité sur AWS (région Paris, trois
zones de disponibilité), réalisée pour la VAE du titre professionnel Administrateur
Système DevOps. Le projet est financé sur fonds propres : tout ce qui est facturé à
l'heure est créé en début de session et détruit en fin de session, par des commandes
`make`.

- [Résumé de l'architecture](#résumé-de-larchitecture)
- [Correspondance avec les compétences du titre](#correspondance-avec-les-compétences-du-titre)
- [Contenu du dépôt](#contenu-du-dépôt)
- [Préparer un nouveau poste de travail](#préparer-un-nouveau-poste-de-travail)
- [Grandes étapes du déploiement](#grandes-étapes-du-déploiement)
- [Accéder aux serveurs et au cluster](#accéder-aux-serveurs-et-au-cluster)
- [Environnements de test](#environnements-de-test)
- [Exploitation au quotidien](#exploitation-au-quotidien)
- [Secrets](#secrets)
- [Commandes make](#commandes-make)
- [Contribuer](#contribuer)
- [Principes du dépôt](#principes-du-dépôt)

## Résumé de l'architecture

Le détail et la justification de chaque choix sont dans le
[dossier de conception](DESIGN.md), qui répond au [cahier des charges](REQUIREMENTS.md).

```
                Internet (clients, scanners, applications chauffeurs, administrateurs)
                      │ HTTPS                                         │ SSH
          ┌───────────▼─────────────┐                          ┌──────▼──────┐
          │ Route 53 + NLB public   │                          │   Bastion   │
          └───────────┬─────────────┘                          └──────┬──────┘
   ┌──────────────────┼────────────────────────┬──────────────────────┼──── NLB interne 6443
   │ zone a           │ zone b                 │ zone c               │     (API Kubernetes)
   │ nœud de gestion  │ nœud de gestion        │ nœud de gestion      │
   │ nœud de travail  │ nœud de travail        │ nœud de travail      │
   │ PostgreSQL       │ PostgreSQL             │ PostgreSQL           │
   └──────────────────┴────────────────────────┴──────────────────────┘
        S3 (sauvegardes, archivage des WAL) · ECR (images) · SES (alertes) · Cognito (supervision)
```

| Couche | Choix | Outil |
| --- | --- | --- |
| Cloud | VPC sur trois zones, sous-réseaux publics et privés, groupes de sécurité en refus par défaut, NLB public (80, 443) vers l'Ingress, NLB interne vers l'API Kubernetes, bastion seul point d'entrée SSH | Terraform |
| Serveurs | Ubuntu 24.04 durci (SSH par clé, fail2ban, ufw, auditd, mises à jour de sécurité), containerd | Ansible |
| Cluster | Kubernetes installé par kubeadm : 3 nœuds de gestion (etcd empilé) et 3 nœuds de travail, un de chaque par zone ; réseau des pods Calico en VXLAN | Ansible |
| Composants du cluster | Pod Security Standards, RBAC, NetworkPolicies, F5 NGINX Ingress, cert-manager (Let's Encrypt), pilote EBS CSI, Sealed Secrets, metrics-server, CloudNativePG et plugin Barman Cloud | Helm (helmfile) |
| Application | Front React et API Node.js, deux exemplaires minimum répartis entre zones, autoscaler de l'API ; PostgreSQL à 3 instances (réplication synchrone, bascule automatique), WAL et sauvegardes quotidiennes vers S3, instantanés EBS | Helm (chart `logistics`) |
| Livraison | GitHub Actions sur runners hébergés, accès AWS par OIDC sans clé permanente, accès aux serveurs et au cluster par le bastion, approbation avant la production | GitHub Actions |
| Supervision | kube-prometheus-stack (Prometheus, Alertmanager, Grafana), sonde externe, objectifs de service, alertes par e-mail (SES), interfaces publiées derrière Amazon Cognito avec MFA | Helm (helmfile) |

Deux environnements identiques, `preprod` et `prod`, partagent le même code (un workspace
Terraform et un fichier de valeurs par environnement). Pour limiter les coûts, les tailles
s'écartent du dossier de conception (nœuds de travail en t3.medium, une seule passerelle
NAT) : les valeurs de conception restent disponibles dans
`terraform/platform/environments/design.tfvars.example`.

## Correspondance avec les compétences du titre

Chaque compétence du titre professionnel est démontrée par une partie du dépôt, une ou
plusieurs commandes qui en produisent la preuve, et un document.

| Compétence | Où dans le dépôt | Commandes | Documents |
| --- | --- | --- | --- |
| C1. Automatiser la création de serveurs à l'aide de scripts | `terraform/platform/modules/compute` (instances, cloud-init), `ansible/roles/common`, `ansible/roles/containerd` | `make up`, `make config` | [terraform/README.md](terraform/README.md), [ansible/README.md](ansible/README.md) |
| C2. Automatiser le déploiement d'une infrastructure | `terraform/` (modules, un workspace par environnement), `ansible/site.yml`, `helm/platform/` | `make up`, `make config`, `make platform` | [terraform/README.md](terraform/README.md), [helm/platform/README.md](helm/platform/README.md) |
| C3. Sécuriser l'infrastructure | `terraform/platform/modules/security`, `ansible/roles/hardening`, `helm/platform/charts/cluster-base` (Pod Security, RBAC, NetworkPolicies), `.gitleaks.toml` | `make audit LABEL=before\|after`, `make platform-check`, `make lint` (Checkov), `make app-scan` (Trivy) | [docs/matrice-flux.md](docs/matrice-flux.md), [docs/reseau.md](docs/reseau.md) |
| C4. Mettre l'infrastructure en production dans le cloud | `terraform/platform/environments/prod.tfvars`, environnements GitHub `prod` et `prod-infra` (approbation) | `make up ENV=prod`, pipeline `infra` | [docs/pipelines.md](docs/pipelines.md), [COST-ESTIMATE.md](COST-ESTIMATE.md) |
| C5. Préparer un environnement de test | `app/compose.yaml`, `ansible/molecule/`, `terraform/platform/tests/`, environnement `preprod` | `make app-local-up`, `make molecule`, `make test` | [Environnements de test](#environnements-de-test), [app/README.md](app/README.md) |
| C6. Gérer le stockage des données | `terraform/platform/modules/storage` (S3, instantanés EBS), `helm/logistics` (CloudNativePG), `helm/platform` (pilote EBS CSI, Barman Cloud) | `make db-check`, `make db-backup`, `make db-snapshot`, `make db-restore-test` | [docs/restauration.md](docs/restauration.md), [helm/README.md](helm/README.md#données-phase-5) |
| C7. Gérer des containers | `app/api/Dockerfile`, `app/front/Dockerfile`, cluster Kubernetes (`ansible/roles/kubernetes`), chart `helm/logistics` | `make app-build`, `make app-scan`, `make app-push`, `make app-deploy`, `make app-check` | [app/README.md](app/README.md), [helm/README.md](helm/README.md) |
| C8. Automatiser la mise en production d'une application avec une plateforme | `.github/workflows/app.yml` et `app-deploy.yml` | pipeline `app` (préproduction, approbation, production, retour arrière) | [docs/pipelines.md](docs/pipelines.md#pipeline-app) |
| C9. Définir et mettre en place des statistiques de services | `helm/platform/charts/monitoring-config` (règles SLO, tableaux de bord), mesures métier de l'API | `make lint-monitoring`, `make traffic`, `make grafana` | [docs/supervision.md](docs/supervision.md#indicateurs-de-service-c9) |
| C10. Exploiter une solution de supervision | `helm/platform` (kube-prometheus-stack, blackbox exporter, oauth2-proxy), alertes, fiches de procédure | `make monitoring-check`, `make alert-test`, `make monitoring-access` | [docs/supervision.md](docs/supervision.md), [docs/fiches/README.md](docs/fiches/README.md) |

## Phases de réalisation

Le projet a été construit en phases successives, chacune livrant une couche de la plateforme
et ses preuves. Les commentaires du code et les documents y font parfois référence
(« phase 3 », « phase 6 »).

| Phase | Contenu | Compétences | Preuves |
| --- | --- | --- | --- |
| 0. Préparation | Compte AWS (MFA, IAM Identity Center, budget, CloudTrail), domaine Route 53, dépôt et crochets Gitleaks, socle `terraform/bootstrap` (état Terraform, rôles OIDC des pipelines, SES, ECR) | C3, C4 | `make check` |
| 1. Infrastructure cloud | Modules Terraform `network`, `security`, `compute`, `load_balancing`, `storage`, sur trois zones ; matrice des flux | C1, C2, C3 | `make up`, `make test`, `make lint` |
| 2. Configuration des serveurs | Ansible : configuration de base, durcissement, containerd, cluster Kubernetes kubeadm, Calico ; tests Molecule | C1, C2, C3, C5 | `make config` (idempotence), `make audit`, `make molecule` |
| 3. Sécurité et composants du cluster | helmfile : Pod Security, RBAC, NetworkPolicies, cert-manager, Sealed Secrets, NGINX Ingress, pilote EBS CSI, CloudNativePG | C2, C3 | `make platform`, `make platform-check` |
| 4. Conteneurisation et déploiement | API et front, images Docker analysées par Trivy, chart `helm/logistics`, environnement local Docker Compose | C5, C7 | `make app-scan`, `make app-deploy`, `make app-check` |
| 5. Données | PostgreSQL répliqué sur trois zones, sauvegardes et archivage des WAL vers S3, instantanés EBS, restauration à un instant donné | C6 | `make db-check`, `make db-restore-test` |
| 6. Livraison automatisée | Pipelines GitHub Actions `infra`, `config`, `platform` et `app`, approbation avant la production, retour arrière automatique | C2, C4, C8 | [docs/pipelines.md](docs/pipelines.md) |
| 7. Supervision | kube-prometheus-stack, sonde externe, objectifs de service, tableaux de bord, alertes par e-mail, fiches de procédure, accès par Cognito | C9, C10 | `make monitoring-check`, `make alert-test` |

Les phases suivantes, prévues, portent sur l'exploitation (perte d'une zone, mises à jour
par procédure, test de charge) puis sur la création de la production.

## Contenu du dépôt

| Dossier | Contenu | Détails |
| --- | --- | --- |
| `terraform/bootstrap/` | Socle permanent, appliqué une seule fois : compartiment de l'état Terraform, fédération OIDC et rôles IAM des pipelines, domaine et identifiants SMTP d'Amazon SES, registre ECR, groupe d'utilisateurs Cognito | [terraform/README.md](terraform/README.md) |
| `terraform/platform/` | Environnements éphémères, créés et détruits à chaque session : modules `network`, `security`, `compute`, `load_balancing`, `storage` ; variables par environnement dans `environments/`, tests hors ligne dans `tests/` | [terraform/README.md](terraform/README.md) |
| `ansible/` | Playbook `site.yml` (durcissement des serveurs et création du cluster), rôles `common`, `hardening`, `containerd`, `kubernetes`, `cni` ; inventaires dynamiques et coffres chiffrés par environnement (`inventories/<env>/`) ; tests Molecule ; audit Lynis (`audit.yml`) | [ansible/README.md](ansible/README.md) |
| `helm/platform/` | Tout ce qui tourne dans le cluster sauf l'application, décrit dans `helmfile.yaml.gotmpl` : charts locaux (`cluster-base`, `cluster-issuers`, `monitoring-config`), valeurs par release et par environnement | [helm/platform/README.md](helm/platform/README.md) |
| `helm/logistics/` | Chart de l'application : front, API, cluster PostgreSQL, Ingress, secrets scellés par environnement | [helm/README.md](helm/README.md) |
| `app/` | Application de démonstration : `api/` (Node.js, Fastify), `front/` (React, NGINX), Dockerfiles, environnement local Docker Compose (`compose.yaml`, `local/`) | [app/README.md](app/README.md) |
| `scripts/` | Scripts appelés par les commandes `make` (vérifications de fin de session, coffre, preuves de chaque phase, sauvegardes, restauration, trafic simulé) et `ci/` pour les pipelines ; `use-env.sh` et `use-env.ps1` pour utiliser kubectl à la main | Commentaire en tête de chaque script |
| `.github/workflows/` | Pipelines `infra`, `config`, `platform`, `app` (et leurs modèles réutilisables `ansible-run`, `helmfile-run`, `app-deploy`), contrôles `lint` et `gitleaks` | [docs/pipelines.md](docs/pipelines.md) |
| `docs/` | Documents techniques : [schéma réseau](docs/reseau.md), [matrice des flux](docs/matrice-flux.md), [chaîne de livraison](docs/pipelines.md), [supervision](docs/supervision.md), [procédure de restauration](docs/restauration.md), [fiches de procédure des alertes](docs/fiches/README.md) | |

À la racine : les documents de référence ([cahier des charges](REQUIREMENTS.md),
[dossier de conception](DESIGN.md) et [chiffrage](COST-ESTIMATE.md)), le `Makefile` (point
d'entrée de toutes les opérations), la configuration
des crochets pre-commit (`.pre-commit-config.yaml`) et de Gitleaks (`.gitleaks.toml`). Les
journaux des commandes chronométrées et des preuves sont écrits dans `.logs/`, ignoré par
Git.

## Préparer un nouveau poste de travail

Le poste de référence est Windows avec **WSL (Ubuntu 24.04)** : Ansible ne fonctionne pas
sous Windows et le `Makefile` utilise bash. Toutes les commandes ci-dessous se lancent dans
WSL, à la racine du dépôt.

### 1. Outils

| Outil | Version | Utilisé par |
| --- | --- | --- |
| Git, `make`, `curl`, `python3-venv`, `rsync` | paquets Ubuntu | tout ; `rsync` pour Molecule |
| Terraform | 1.10 ou plus récent | `terraform/` |
| AWS CLI | v2 | toutes les commandes qui touchent AWS |
| Docker | Docker Desktop avec l'intégration WSL | images, environnement local, Molecule, Trivy |
| Helm | 4 | `helm/` |
| kubectl | même version mineure que le cluster (1.37) | accès au cluster |
| GitHub CLI (`gh`) | récente | `make github-setup` |
| Facultatifs | Checkov, kubeconform, actionlint, shellcheck | `make lint`, `app-lint`, `platform-lint`, `lint-ci` (étape sautée s'ils manquent, sauf shellcheck) |

```sh
sudo apt install git make curl python3-venv rsync
```

### 2. Dépôt, crochets et dépendances

```sh
git clone <url du dépôt> && cd vae-plateforme-logistique
python3 -m venv ~/.venvs/vae && . ~/.venvs/vae/bin/activate
pip install pre-commit && pre-commit install   # Gitleaks, terraform fmt, YAML, clés privées
make ansible-deps                              # ansible-core, collections, boto3, ansible-lint, Molecule
make helm-deps                                 # helmfile et le greffon helm-diff, empreintes vérifiées
```

Activer l'environnement Python (`. ~/.venvs/vae/bin/activate`) dans chaque nouveau
terminal avant les commandes Ansible ou helmfile.

### 3. Accès et secrets

```sh
aws configure sso          # profil vae-admin, région eu-west-3 (IAM Identity Center)
make login                 # aws sso login --profile vae-admin, à refaire quand la session expire
gh auth login              # seulement pour make github-setup
```

| Élément | Emplacement attendu | Comment l'obtenir |
| --- | --- | --- |
| Clé SSH d'administration | `~/.ssh/vae-plateforme` et `.pub` | Copier la paire existante, ou en créer une : `ssh-keygen -t ed25519 -f ~/.ssh/vae-plateforme`. Une nouvelle clé est installée sur les serveurs au prochain `make up` |
| Mot de passe du coffre Ansible | `~/.config/vae-plateforme/vault-password` | Le copier depuis le gestionnaire de mots de passe (`chmod 600`). Les coffres `vault.yml` sont commités, chiffrés |
| Clé SSH des pipelines | `~/.ssh/vae-pipeline` | Facultative sur le poste : créée par `make github-setup`, une seule fois pour le dépôt |

### 4. Vérifier l'installation sans rien créer

```sh
make help            # liste commentée de toutes les commandes
make test            # tests Terraform avec un fournisseur AWS simulé
make lint            # terraform fmt, validate, Checkov
make platform-lint   # rendu de toutes les releases du cluster, sans cluster ni coffre
make app-test        # tests de l'API
make check           # ressources AWS facturables restantes (doit être vide hors session)
```

## Grandes étapes du déploiement

Chaque étape est décrite en détail dans le README de sa partie. Toutes les commandes
prennent `ENV=preprod` (valeur par défaut) ou `ENV=prod`.

| Étape | Commandes | Fréquence | Documentation |
| --- | --- | --- | --- |
| 0. Socle permanent | `terraform apply` dans `terraform/bootstrap`, puis `make vault-init ENV=<env>` et `make github-setup` | une seule fois | [terraform/README.md](terraform/README.md#amorçage-du-socle), [ansible/README.md](ansible/README.md#prérequis-sur-le-poste), [docs/pipelines.md](docs/pipelines.md#mise-en-route) |
| 1. Infrastructure AWS | `make up` (plan, confirmation, création chronométrée) | chaque session | [terraform/README.md](terraform/README.md#cycle-dune-session) |
| 2. Serveurs et cluster Kubernetes | `make config` (deux fois pour prouver l'idempotence), `make audit` | chaque session | [ansible/README.md](ansible/README.md#cycle-dune-session) |
| 3. Composants du cluster et supervision | `make tunnel` dans un second terminal, puis `make platform`, `make platform-check` | chaque session | [helm/platform/README.md](helm/platform/README.md#utilisation), [docs/supervision.md](docs/supervision.md) |
| 4. Application | `make app-build app-scan`, `make app-push` (commit propre), `make app-seal`, `make app-deploy`, `make app-check` | à chaque version | [helm/README.md](helm/README.md#déployer-en-préproduction), [app/README.md](app/README.md#commandes) |
| 5. Données | `make db-check`, `make db-backup`, `make db-restore-test` | preuves et tests | [helm/README.md](helm/README.md#données-phase-5), [docs/restauration.md](docs/restauration.md) |
| Fin de session | `make down` (destruction, volumes du cluster, puis `make check`) | chaque session | [terraform/README.md](terraform/README.md#cycle-dune-session) |

Une session type :

```sh
make login
make up ENV=preprod
make config ENV=preprod
make tunnel ENV=preprod          # second terminal, à laisser ouvert
make platform ENV=preprod
make app-deploy ENV=preprod
# ... travail ...
make down ENV=preprod            # se termine par make check : la liste doit être vide
```

Une fois le socle en place, les étapes 1 à 4 peuvent aussi passer par les pipelines
GitHub Actions (demande de fusion, puis fusion sur `main` et approbation) : voir
[docs/pipelines.md](docs/pipelines.md).

## Accéder aux serveurs et au cluster

Les serveurs n'ont pas d'adresse publique et l'API Kubernetes n'est joignable que depuis
le réseau privé : tout passe par le bastion (`bastion.<env>.vae-ambre-bertucci.eu`). En
production, le bastion n'accepte que l'adresse publique du poste au moment de `make up` ;
si elle change, relancer `make up` met la règle à jour.

### SSH

```sh
make ssh ENV=preprod
```

[`scripts/ssh-node.sh`](scripts/ssh-node.sh) liste les serveurs en marche de
l'environnement (nom, rôle, zone, adresse privée), demande lequel ouvrir, puis se
connecte en compte `ubuntu`, par rebond sur le bastion pour les nœuds. Il utilise la
même clé et le même fichier `ansible/.ansible/known_hosts-<env>` qu'Ansible ; ce fichier
est vidé par `make down`, car les clés d'hôte changent à chaque création.

Pour un client SSH classique, `terraform -chdir=terraform/platform output -raw ssh_config`
donne le bloc à ajouter à `~/.ssh/config`.

### kubectl et helm

`make config` écrit le kubeconfig de chaque environnement dans
`ansible/.kube/kubeconfig-<env>` (ignoré par Git). Il vise
`api.<env>.vae-ambre-bertucci.eu:6443`, rendu accessible sur le poste par un tunnel SSH
vers le répartiteur interne :

```sh
make tunnel ENV=preprod                # terminal 1 : tunnel sur le port local 6443, à laisser ouvert
source scripts/use-env.sh preprod      # terminal 2 (bash, zsh) : exporte KUBECONFIG et VAE_ENV
kubectl get nodes -o wide
```

```powershell
. .\scripts\use-env.ps1 preprod        # équivalent PowerShell (point et espace au début)
```

Les commandes `make` qui parlent au cluster (`platform`, `app-deploy`, `*-check`,
`grafana`...) choisissent elles-mêmes le bon kubeconfig : seul le tunnel est nécessaire.
Les deux environnements utilisent le même port local, donc un seul tunnel à la fois :
changer d'environnement demande de relancer le tunnel.

### Interfaces de supervision

`make monitoring-access ENV=preprod` affiche les adresses publiques de Grafana, Prometheus
et Alertmanager, protégées par Amazon Cognito (compte nominatif et MFA), ainsi que le mot
de passe de secours du compte local de Grafana. Sans Ingress ni Cognito, `make grafana`,
`make prometheus` et `make alertmanager` ouvrent la même interface sur `localhost` à
travers le tunnel.

## Environnements de test

Chaque niveau se teste d'abord sans rien payer, puis en préproduction, qui a les mêmes
tailles et le même code que la production.

| Environnement | Ce qui est testé | Commandes | Coût |
| --- | --- | --- | --- |
| Tests hors ligne | Code Terraform avec un fournisseur AWS simulé, rendu des charts et des releases, règles de supervision et leurs tests unitaires, code des pipelines | `make test`, `make lint`, `make platform-lint`, `make app-lint`, `make lint-monitoring`, `make lint-ci` | gratuit |
| Conteneur Molecule | Rôles Ansible `common`, `hardening`, `containerd` et paquets Kubernetes dans un conteneur Ubuntu 24.04 avec systemd, puis idempotence | `make molecule` | gratuit |
| Local (Docker Compose) | Application complète : base PostgreSQL, migrations, 500 colis de test, API, front, passerelle à la place de l'Ingress, avec les mêmes contraintes qu'en cluster (non root, lecture seule, aucune capacité) | `make app-local-up`, `make traffic ENV=local`, `make app-local-down` | gratuit |
| Préproduction (`preprod`) | Infrastructure complète, recréée à chaque session : déploiements, preuves de chaque phase, restauration, test d'alerte, mises à jour | `make up`, puis les commandes `*-check` | environ 0,45 USD par heure |
| Production (`prod`) | Mêmes tailles et même code ; n'est modifiée qu'après la préproduction, avec approbation dans les pipelines | `make up ENV=prod` | environ 0,45 USD par heure |

En préproduction, les certificats viennent de l'émetteur de test de Let's Encrypt (limite
de 5 certificats par semaine pour les mêmes noms) ; `ISSUER=letsencrypt-production` sert
pour les captures. Les données de test sont rechargées à chaque création. En local, les
identifiants sont fixés dans `app/compose.yaml` (`local-only-*`) et ne servent nulle part
ailleurs.

## Exploitation au quotidien

### Objectifs de service

| Réf. | Indicateur | Objectif |
| --- | --- | --- |
| SLO1 | Disponibilité mensuelle de l'application, mesurée par la sonde externe | 99,9 % |
| SLO2 | 95e centile du temps de réponse de l'API | moins de 500 ms |
| SLO3 | Délai de détection d'un incident (panne jusqu'à l'e-mail) | moins de 2 minutes |
| SLO4 | Perte de données maximale (RPO) | 5 minutes |
| SLO5 | Durée maximale de remise en service (RTO) | 30 minutes |

Les séries Prometheus, les tableaux de bord Grafana (dossier « VAE ») et le calcul de
chaque indicateur sont décrits dans la [supervision](docs/supervision.md).

### Alertes

Alertmanager envoie un e-mail par Amazon SES pour huit alertes. Chaque alerte critique
renvoie à sa fiche de procédure :

| Alerte | Gravité | Fiche |
| --- | --- | --- |
| `ApplicationUnreachable` : sonde externe en échec pendant 1 minute | critique | [Application injoignable](docs/fiches/application-injoignable.md) |
| `ApiErrorRateHigh` : plus de 2 % de réponses 5xx pendant 5 minutes | critique | [Erreurs de l'API](docs/fiches/erreurs-api.md) |
| `NodeDown` : serveur muet depuis 2 minutes | critique | [Nœud indisponible](docs/fiches/noeud-indisponible.md) |
| `DatabaseBackupMissing` : aucune sauvegarde réussie depuis 24 heures | critique | [Sauvegarde manquante](docs/fiches/sauvegarde-manquante.md) |
| `ApiLatencyHigh`, `DatabaseReplicationLag`, `DiskSpaceHigh`, `TlsCertificateExpiringSoon` | avertissement | [supervision](docs/supervision.md#alertes) |

### Après une alerte reçue par e-mail

```sh
make login
make tunnel ENV=prod                 # terminal 1, reste ouvert
source scripts/use-env.sh prod       # terminal 2
make monitoring-check ENV=prod       # cibles, objectifs et alertes en cours
make monitoring-access ENV=prod      # adresses de Grafana, Prometheus et Alertmanager
```

Suivre ensuite la fiche de l'alerte : diagnostic, rétablissement, puis consigner l'heure de
l'alerte, la cause, l'action et la durée d'indisponibilité (tableau « Disponibilité et
objectifs » de Grafana). Un silence se pose dans Alertmanager (groupe Cognito `admins`).

### Contrôles réguliers

| Contrôle | Commande | Document |
| --- | --- | --- |
| État de la supervision, des cibles et des objectifs | `make monitoring-check` | [supervision](docs/supervision.md#mise-en-route-et-preuves) |
| Réplication, archivage des WAL, sauvegardes, instantanés | `make db-check` | [helm/README.md](helm/README.md#données-phase-5) |
| Restauration de test chronométrée (mensuelle) | `make db-restore-test` | [docs/restauration.md](docs/restauration.md) |
| Chaîne d'alerte de bout en bout, chronométrée | `make alert-test` | [supervision](docs/supervision.md) |
| Audit de sécurité des serveurs | `make audit LABEL=after` | [ansible/README.md](ansible/README.md) |
| Ressources facturables restantes en fin de session | `make check` | [terraform/README.md](terraform/README.md) |

## Secrets

Aucun secret n'est en clair dans le dépôt ni dans son historique (Gitleaks en crochet et
dans la CI), et aucune clé d'accès AWS permanente n'existe.

| Secret | Où il est stocké | Qui le lit | Comment le changer |
| --- | --- | --- | --- |
| Accès AWS de l'administratrice | Session IAM Identity Center temporaire (profil `vae-admin`) | AWS CLI, Terraform, scripts | `make login` à l'expiration |
| Accès AWS des pipelines | Aucun stockage : jeton OIDC échangé contre un rôle IAM pour une heure | pipelines | rôles dans `terraform/bootstrap/roles.tf` |
| Mot de passe du coffre Ansible | `~/.config/vae-plateforme/vault-password` (hors dépôt), gestionnaire de mots de passe, secret GitHub `ANSIBLE_VAULT_PASSWORD` | `make config`, `make platform`, `make app-seal`, pipelines config et platform | `ansible-vault rekey` des coffres, puis `make github-setup` |
| Clés du cluster (chiffrement des Secrets dans etcd, certificats des nœuds de gestion), clé Sealed Secrets, mot de passe de la base, jetons de l'API, mot de passe de secours de Grafana, clés des cookies oauth2-proxy | `ansible/inventories/<env>/group_vars/all/vault.yml`, chiffré avec Ansible Vault et commité | Ansible, helmfile (au rendu, en mémoire) | `make vault-edit`, puis `make config`, `make platform` ou `make app-seal` et `make app-deploy` selon le secret |
| Identifiants SMTP des alertes (SES), clients Cognito de la supervision | Sorties de `terraform/bootstrap`, recopiées dans le coffre | Alertmanager, Grafana, oauth2-proxy | `terraform apply` du socle, `make vault-init`, puis `make platform` |
| Secrets de l'application dans le cluster | `helm/logistics/environments/<env>.secrets.yaml` : SealedSecrets commités, lisibles seulement par le contrôleur de l'environnement | contrôleur Sealed Secrets | `make app-seal`, puis `make app-deploy` |
| Clé SSH d'administration | `~/.ssh/vae-plateforme` sur le poste ; partie publique dans la variable GitHub `SSH_PUBLIC_KEY` | `make ssh`, `make tunnel`, Ansible | nouvelle paire, `make github-setup`, puis `make up` |
| Clé SSH des pipelines | `~/.ssh/vae-pipeline` sur le poste, secret GitHub `PIPELINE_SSH_PRIVATE_KEY` (environnements `preprod`, `prod`) | pipelines config, platform, app | supprimer la paire, `make github-setup` (la recrée), puis `make config` |
| Identifiant du compte AWS, adresse d'administration | Secrets GitHub `AWS_ACCOUNT_ID`, `ADMIN_CIDRS` | pipelines (masqués dans les journaux) | `make github-setup` |
| Comptes Cognito de la supervision | Mot de passe et application TOTP de chaque personne, dans aucun fichier du projet | Amazon Cognito | changement par la personne à la connexion |
| Jetons Kubernetes des pipelines, jeton de jonction des nœuds | Aucun stockage : créés pour une heure ou 30 minutes à chaque exécution | pipelines, Ansible | rien à faire |

Les détails sont dans [ansible/README.md](ansible/README.md#prérequis-sur-le-poste),
[helm/README.md](helm/README.md#secrets),
[helm/platform/README.md](helm/platform/README.md#secrets) et
[docs/pipelines.md](docs/pipelines.md#secrets-et-variables).

## Commandes make

`make help` affiche la liste commentée. Les variables les plus utiles : `ENV`
(`preprod` par défaut, ou `prod`), `PROFILE` (profil AWS, `vae-admin`), `REGION`
(`eu-west-3`). Les commandes marquées « tunnel » demandent `make tunnel ENV=...` ouvert
dans un autre terminal.

### Cycle de session et infrastructure (Terraform)

| Commande | Effet |
| --- | --- |
| `make login` | Connexion SSO du profil AWS |
| `make init ENV=...` | Initialise Terraform et sélectionne le workspace de l'environnement (appelé par les suivantes) |
| `make plan ENV=...` | Montre ce que `make up` changerait, sans rien appliquer |
| `make up ENV=...` | Plan, confirmation, puis création chronométrée de l'environnement |
| `make down ENV=...` | Destruction de l'environnement et des volumes EBS créés par le cluster, puis `make check` |
| `make check` | Liste les ressources facturables restantes dans la région (doit être vide) |
| `make outputs ENV=...` | Écrit les sorties Terraform dans `ansible/inventories/generated/<env>.json` |
| `make test` | Tests hors ligne du code Terraform (aucun accès AWS) |
| `make lint` | `terraform fmt`, `validate` et analyse de sécurité Checkov |

### Serveurs et cluster (Ansible)

| Commande | Effet |
| --- | --- |
| `make ansible-deps` | Installe ansible-core, les collections, ansible-lint et Molecule |
| `make vault-init ENV=...` | Crée le coffre chiffré de l'environnement, ou ajoute les secrets manquants |
| `make vault-edit ENV=...` | Affiche ou modifie le coffre |
| `make inventory ENV=...` | Affiche l'inventaire dynamique |
| `make config ENV=...` | Configure les serveurs et crée le cluster (chronométré) |
| `make config-check ENV=...` | Même playbook en exécution à blanc (`--check --diff`) |
| `make audit ENV=... LABEL=before\|after` | Audit Lynis de tous les serveurs |
| `make lint-ansible` | ansible-lint |
| `make molecule` | Tests des rôles dans un conteneur (Docker) |

### Accès

| Commande | Effet |
| --- | --- |
| `make ssh ENV=...` | Choix d'un serveur dans une liste et session SSH |
| `make tunnel ENV=...` | Tunnel SSH vers l'API Kubernetes (port local 6443) |

### Composants du cluster (helmfile)

| Commande | Effet |
| --- | --- |
| `make helm-deps` | Installe helmfile et le greffon helm-diff |
| `make platform ENV=...` | Installe ou met à jour les composants du cluster (tunnel, chronométré) |
| `make platform-diff ENV=...` | Ce que `make platform` changerait (tunnel) |
| `make platform-lint` | Rendu de toutes les releases sans cluster ni coffre, validation des schémas |
| `make platform-check ENV=... [ISSUER=letsencrypt-production] [KEEP=true]` | Preuves de la phase 3 : Pod Security, NetworkPolicy, volume EBS, HTTPS (tunnel) |

### Application

| Commande | Effet |
| --- | --- |
| `make app-test` | Tests de l'API dans l'image de construction |
| `make app-build` | Images de l'API et du front, étiquetées par le commit Git |
| `make app-scan` | Analyse Trivy, échec sur une vulnérabilité critique corrigeable |
| `make app-local-up` / `make app-local-down` | Application complète sur le poste (Docker Compose, gratuit) / arrêt et suppression des données |
| `make app-lint` | `helm lint`, rendu et validation des schémas du chart |
| `make app-push` | Envoie vers ECR les images d'un commit propre |
| `make app-seal ENV=...` | Scelle les secrets de l'application à partir du coffre |
| `make app-tokens ENV=...` | Affiche les jetons d'écriture et d'administration de l'API |
| `make app-deploy ENV=... [ISSUER=...] [HELM_ARGS="--set ..."]` | Déploiement Helm, retour arrière automatique en cas d'échec (tunnel) |
| `make app-check ENV=...` | Preuves de la phase 4 : répartition, sondes, autoscaler, budgets, HTTPS (tunnel) |
| `make traffic ENV=local\|preprod\|prod [RATE=2] [DURATION=10m] [WRITE_RATIO=0.2]` | Lectures et écritures simulées sur l'API publique (`CONFIRM=yes` en production) |

### Données

| Commande | Effet |
| --- | --- |
| `make db-check ENV=...` | Preuves de la phase 5 : réplication, archivage des WAL, sauvegardes, instantanés (tunnel) |
| `make db-backup ENV=...` | Sauvegarde de base immédiate vers S3 (tunnel) |
| `make db-snapshot ENV=...` | Instantané EBS immédiat des volumes de la base |
| `make db-restore-test ENV=... [KEEP=true]` | Restauration à un instant donné, chronométrée, dans l'espace `restore` (tunnel) |

### Pipelines

| Commande | Effet |
| --- | --- |
| `make github-setup` | Environnements, secrets et variables GitHub des pipelines (idempotent) |
| `make lint-ci` | actionlint et shellcheck des workflows et des scripts |

### Supervision

| Commande | Effet |
| --- | --- |
| `make lint-monitoring` | promtool hors ligne : règles, tests des règles, requêtes des tableaux de bord |
| `make monitoring-check ENV=...` | Preuves de la phase 7 : exemplaires et zones, cibles, objectifs, alertes (tunnel) |
| `make monitoring-access ENV=...` | Adresses publiques des interfaces et mot de passe de secours de Grafana |
| `make grafana` / `prometheus` / `alertmanager ENV=...` | Interface sur `localhost:3000`, `9090` ou `9093` (tunnel) |
| `make alert-test ENV=...` | Panne provoquée, alerte et e-mail, chronométrés |

## Contribuer

1. Partir de `main` à jour et créer une branche ; `main` n'accepte que des demandes de
   fusion.
2. Les crochets pre-commit tournent à chaque commit : Gitleaks, détection de clés privées,
   gros fichiers, YAML, espaces en fin de ligne, `terraform fmt`.
3. Avant d'envoyer, lancer les contrôles de la partie modifiée ; ce sont ceux que lancent
   les pipelines sur la demande de fusion :

   | Partie modifiée | Contrôles locaux | Pipeline |
   | --- | --- | --- |
   | `terraform/` | `make test`, `make lint` | `infra` : plan de chaque environnement commenté dans la demande |
   | `ansible/` | `make lint-ansible`, `make molecule`, `make config-check` | `config` |
   | `helm/platform/` | `make platform-lint`, `make lint-monitoring`, `make platform-diff` | `platform` |
   | `app/`, `helm/logistics/` | `make app-test`, `make app-lint`, `make app-build app-scan` | `app` |
   | `.github/`, `scripts/` | `make lint-ci` | `lint` |
   | tout le dépôt | crochets pre-commit | `gitleaks` |

4. Ouvrir la demande de fusion, relire le plan ou le résultat des contrôles, puis
   fusionner : les pipelines appliquent la modification aux environnements créés,
   préproduction d'abord, production après approbation.
5. Les secrets ne sont jamais commités en clair : ils vont dans le coffre Ansible
   (`make vault-edit`), puis sont scellés pour l'application (`make app-seal`). Voir
   [Secrets](#secrets).
6. Code, noms de fichiers, variables et commentaires en anglais ; documentation en
   français. Une modification de comportement met à jour le README de la partie concernée.

## Principes du dépôt

- **Un outil par couche** : Terraform pour AWS, Ansible pour les serveurs et la création
  du cluster, Helm pour tout ce qui tourne dans le cluster.
- **Fonds propres** : seul le socle (état Terraform, identités, DNS, SES, registre
  d'images, comptes Cognito) reste entre les sessions. Tout le reste est recréé par
  `make up` et détruit par `make down`, et `make check` confirme qu'il ne reste rien.
- **Aucune clé permanente** : administration par IAM Identity Center, pipelines par OIDC.
  Seule exception : la clé SMTP des alertes (Amazon SES), limitée à un expéditeur et un
  destinataire ([supervision](docs/supervision.md)).
- **Aucun secret en clair** : Ansible Vault et Sealed Secrets dans le dépôt, Gitleaks en
  crochet pre-commit et dans la CI.
- **Fusion uniquement par demande de fusion** sur `main`.
- **Langue** : le code (noms de fichiers, variables, ressources, commentaires) est en
  anglais ; la documentation est en français.
