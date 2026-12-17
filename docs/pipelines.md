# Chaîne de livraison (phase 6)

Quatre pipelines GitHub Actions couvrent l'infrastructure, la configuration des serveurs,
les composants du cluster et l'application (dossier de conception, section 6), un par
outil : Terraform, Ansible, Helm (helmfile) et Helm (chart de l'application). Ils tournent sur les runners hébergés
par GitHub, sans serveur de livraison à maintenir, et n'ont aucune clé d'accès permanente.

| Pipeline | Nom dans GitHub | Fichier | Déclencheurs | Étapes |
| --- | --- | --- | --- | --- |
| infra | Infrastructure (Terraform) | `.github/workflows/infra.yml` | demande de fusion sur `terraform/`, `main` sur `terraform/platform/`, lancement manuel | formatage, validation, tests hors ligne, Checkov, plan commenté dans la demande, apply après approbation |
| config | Server configuration (Ansible) | `.github/workflows/config.yml` (+ `ansible-run.yml`) | demande de fusion et `main` sur `ansible/`, lancement manuel | ansible-lint, contrôle de syntaxe, exécution à blanc `--check --diff`, exécution réelle par le bastion |
| platform | Cluster components (helmfile) | `.github/workflows/platform.yml` (+ `helmfile-run.yml`) | demande de fusion et `main` sur `helm/platform/`, lancement manuel | rendu de toutes les releases et kubeconform, promtool, `helmfile diff`, `helmfile apply` par le bastion |
| app | Application (build and deploy) | `.github/workflows/app.yml` (+ `app-deploy.yml`) | demande de fusion et `main` sur `app/` et `helm/logistics/`, étiquette `v*`, lancement manuel | tests, contrôle du chart, construction, Trivy bloquant, envoi vers ECR, préproduction, approbation, production, retour arrière automatique |
| lint | Pipeline code checks | `.github/workflows/lint.yml` | demande de fusion et `main` sur `.github/` et `scripts/` | actionlint et shellcheck du code des pipelines |
| gitleaks | Secret detection (Gitleaks) | `.github/workflows/gitleaks.yml` | toute demande de fusion, `main` | détection de secrets dans tout l'historique (phase 0) |

## Accès à AWS : un rôle par pipeline, par OIDC (SEC4, SEC5)

GitHub délivre à chaque job un jeton OIDC signé qui décrit son contexte (dépôt, branche,
environnement GitHub). AWS l'échange contre des identifiants temporaires (une heure au
plus) d'un rôle IAM, seulement si ce contexte figure dans la politique de confiance du
rôle (`terraform/bootstrap/roles.tf`).

| Rôle IAM | Contexte autorisé | Droits |
| --- | --- | --- |
| `infra-plan` | demande de fusion, branche `main` hors environnement | lecture seule, état Terraform des environnements |
| `infra-apply` | environnements GitHub `preprod-infra`, `prod-infra` (approbation obligatoire) | création et destruction des environnements, IAM limité au chemin `/vae/` |
| `config` | environnements `preprod`, `prod` | inventaire EC2, règle temporaire sur le groupe du bastion (pipelines config et platform) |
| `app` | environnements `preprod`, `prod` | envoi d'images vers `vae/*` dans ECR, règle temporaire sur le groupe du bastion |

Les pipelines config et platform utilisent aussi `infra-plan`, en lecture seule et sans
environnement GitHub, pour trouver les environnements créés (bastion en marche) avant de
demander une approbation.

Le rôle le plus puissant, `infra-apply`, n'est jamais atteint sans décision humaine :
seuls les environnements `*-infra`, qui exigent une approbation, peuvent l'obtenir. Aucun
rôle ne peut modifier l'état du socle ni les rôles des pipelines eux-mêmes.

## Accès aux serveurs et au cluster : par le bastion (flux F5)

Les nœuds n'ont pas d'adresse publique et l'API Kubernetes reste privée (SEC1). Les jobs
qui touchent les serveurs ou le cluster passent par le bastion, comme le poste
d'administration :

1. `scripts/ci/runner-access.sh open` ajoute l'adresse publique du runner (`/32`) au
   groupe de sécurité du bastion, avec la description `F5 GitHub Actions runner <run>`.
   GitHub publie plusieurs milliers de plages d'adresses, bien au-delà des 60 règles d'un
   groupe de sécurité : ouvrir toutes ces plages en permanence n'est ni possible ni
   souhaitable.
2. Le job se connecte avec la **clé SSH du pipeline**, distincte de la clé
   d'administration : elle se révoque seule, et les journaux sshd les distinguent.
   cloud-init l'installe sur le compte `ubuntu` à la création des serveurs (variable
   Terraform `pipeline_ssh_public_key`), le rôle Ansible `common` la maintient.
3. `scripts/ci/runner-access.sh close` retire la règle à la fin du job, même après un
   échec (`if: always()`). Une règle laissée par un job annulé est retirée au job
   suivant : les jobs d'un même environnement ne se chevauchent jamais (groupe de
   concurrence `cluster-<env>`).

Pour Helm, `scripts/ci/cluster-access.sh` ouvre un tunnel SSH vers l'API, puis demande sur
le premier nœud de gestion un **jeton d'une heure d'un compte de service**
(`kubectl create token`) : aucun identifiant du cluster n'est stocké dans GitHub.

| Pipeline | Compte de service | Droits |
| --- | --- | --- |
| app | `app/app-deployer` | objets du chart de l'application dans l'espace `app` seulement |
| platform | `kube-system/platform-deployer` | administrateur du cluster : il installe les espaces de noms, les CRD et les droits ; créé par Ansible avec le cluster |

## Approbations : les environnements GitHub

| Environnement GitHub | Approbation | Références autorisées | Utilisé par |
| --- | --- | --- | --- |
| `preprod` | non | `main`, étiquettes `v*` | config, platform, app (envoi ECR et déploiement) |
| `prod` | oui | `main`, étiquettes `v*` | config, platform, app |
| `preprod-infra` | oui | `main` | infra (apply, destroy) |
| `prod-infra` | oui | `main` | infra (apply, destroy) |

Le dépôt étant public, les environnements à approbation sont disponibles sans abonnement
payant. Ambre étant seule sur le projet, l'auto-approbation est autorisée : l'approbation
est une étape de décision explicite, après lecture du plan, de l'exécution à blanc ou du
résultat en préproduction.

## Secrets et variables

Créés et mis à jour par `make github-setup` (`scripts/setup-github.sh`, GitHub CLI). Le
script crée aussi la paire de clés du pipeline (`~/.ssh/vae-pipeline`) si elle n'existe pas.

| Nom | Type | Portée | Contenu |
| --- | --- | --- | --- |
| `AWS_ACCOUNT_ID` | secret | dépôt | identifiant du compte, pour l'ARN des rôles ; masqué dans les journaux |
| `ADMIN_CIDRS` | secret | dépôt | adresse du poste d'administration autorisée sur le bastion (`admin_cidrs`) |
| `SSH_PUBLIC_KEY` | variable | dépôt | clé publique d'administration (paire de clés EC2, compte `ambre`) |
| `PIPELINE_SSH_PUBLIC_KEY` | variable | dépôt | clé publique du pipeline (cloud-init, rôle `common`) |
| `PIPELINE_SSH_PRIVATE_KEY` | secret | `preprod`, `prod` | clé privée du pipeline |
| `ANSIBLE_VAULT_PASSWORD` | secret | `preprod`, `prod` | mot de passe d'Ansible Vault (pipelines config et platform) |

Les secrets d'environnement ne sont remis qu'aux jobs de cet environnement, donc après
approbation pour la production. Le pipeline app n'a pas besoin du mot de passe du coffre :
les secrets de l'application sont scellés et commités.

**Dépôt public.** Les journaux d'exécution et les commentaires sont publics. L'identifiant
du compte, l'adresse d'administration, l'adresse du runner et le jeton Kubernetes sont
masqués dans les journaux, et le plan commenté remplace l'identifiant du compte et
l'adresse d'administration par `<account-id>` et `<admin-cidr>`. Le fichier de plan
binaire, qui contient les valeurs des variables, n'est jamais publié comme artefact.

## Pipeline infra

- **Demande de fusion** : `terraform fmt -check`, `terraform validate` des deux piles,
  `terraform test` (fournisseur AWS simulé), Checkov avec `terraform/platform/.checkov.yaml`
  (exceptions justifiées), puis le plan de `preprod` et de `prod`, commenté dans la demande
  (un commentaire par environnement, mis à jour à chaque envoi).
- **Fusion sur `main`** : nouveau plan ; pour chaque environnement **créé** dont le plan
  change quelque chose, un job d'apply attend l'approbation sur `<env>-infra`, préproduction
  d'abord. Un environnement détruit est ignoré : une fusion ne crée jamais de ressources
  payantes par elle-même.
- **Lancement manuel** (Actions, infra, Run workflow) : `apply` crée ou met à jour un
  environnement, `destroy` le détruit, supprime les volumes du cluster et liste ce qui
  reste de facturable, comme `make down`. La durée de l'apply est affichée (OBJ2).

Le plan approuvé est recalculé dans le job d'apply, sur le même commit, au lieu d'être
transmis comme artefact (voir « Dépôt public »). Entre les deux, seul un changement fait
hors du pipeline sur le même environnement pourrait le modifier ; le journal de l'apply
affiche le plan réellement appliqué.

**Cohérence avec le poste.** `make up` et le pipeline doivent passer les mêmes valeurs
d'accès : relancer `make github-setup` si l'adresse publique du poste a changé, sinon un
apply par le pipeline remplacerait la règle SSH du poste par l'ancienne adresse.

## Pipeline config

- **Demande de fusion** : `ansible-lint` (profil `production`) et
  `ansible-playbook --syntax-check` de chaque playbook, sans accès à AWS.
- **Fusion sur `main`** : pour chaque environnement créé, exécution à blanc
  (`--check --diff`) puis exécution réelle, préproduction puis production. La production
  demande deux approbations : avant l'exécution à blanc, puis avant l'exécution réelle,
  une fois le résultat de l'exécution à blanc lu.
- **Lancement manuel** : un environnement, avec ou sans exécution à blanc, avec des
  arguments supplémentaires (`--tags hardening`, par exemple). Après une création par le
  pipeline infra, l'exécution à blanc n'a pas de sens (rien n'existe encore) : la décocher.

L'exécution à blanc se teste aussi depuis le poste : `make config-check ENV=preprod`. Les
commandes en lecture seule des rôles (état de containerd et de Calico) portent
`check_mode: false` pour s'exécuter aussi dans ce mode. Les tâches qui manipulent des
secrets restent en `no_log` : `--diff` ne les affiche pas.

## Pipeline platform (composants du cluster)

Même déroulé que le pipeline config, avec helmfile à la place d'Ansible
([helm/platform](../helm/platform/README.md)) :

- **Demande de fusion** : `make platform-lint` (`helm lint` et rendu de toutes les releases
  avec les valeurs de préproduction et de faux secrets, kubeconform avec les schémas des
  CRD), puis promtool sur les règles, leurs tests unitaires et les requêtes des tableaux de
  bord. Sans accès à AWS ni au coffre.
- **Fusion sur `main`** : pour chaque environnement créé, `helmfile diff` puis
  `helmfile apply`, préproduction puis production. La production demande deux
  approbations : avant le diff, puis avant l'apply, une fois le diff lu.
- **Lancement manuel** : un environnement, avec ou sans diff, avec des arguments
  supplémentaires (`--selector name=kube-prometheus-stack`, par exemple). Après une
  création, lancer d'abord le pipeline config (cluster), puis celui-ci.

Les secrets viennent du coffre Ansible (`ANSIBLE_VAULT_PASSWORD`), lus par `ansible-vault`
au moment du rendu ; `--suppress-secrets` retire le contenu des Secrets des différences
affichées dans les journaux publics. `helmfile apply` ne met à jour que les releases qui
diffèrent du cluster : un second passage ne change rien.

## Pipeline app

```
demande de fusion : tests ─┬─ construction + Trivy
                  chart ───┘
main, v* :        ... ─ envoi ECR ─ préproduction ─ [approbation] ─ production
```

- **Tests** : `make app-test` (tests de l'API dans l'image de construction).
- **Chart** : `make app-lint` (`helm lint`, rendu, kubeconform avec les schémas des CRD).
- **Construction et Trivy** : `make app-build` et `make app-scan`, étiquette = commit sur
  12 caractères. Le pipeline échoue sur une vulnérabilité **critique** qui a un correctif
  (`--ignore-unfixed`) ; les rapports haute et critique sont gardés en artefact.
- **Envoi vers ECR** : les images analysées sont transmises telles quelles (artefact
  `docker save`) puis envoyées ; une étiquette déjà présente n'est pas renvoyée (dépôts
  immuables).
- **Préproduction** : `helm upgrade --install --rollback-on-failure --wait`, mêmes valeurs
  que `make app-deploy`, puis contrôle de `https://<hôte>/api/version` depuis Internet.
- **Approbation manuelle** puis **production**, avec la même image. Un environnement non
  créé est ignoré, sans demander d'approbation.

**Retour arrière automatique (HA9).** `--rollback-on-failure` (nom Helm 4 de
`--atomic`) remet la révision précédente si la nouvelle n'est pas prête dans le délai.
Démonstration : Actions, app, Run workflow, cocher *break-release*. Le pipeline déploie en
préproduction la même image avec un niveau de journalisation invalide
(`api.logLevel=broken-on-purpose`) : l'API s'arrête au démarrage, les nouveaux exemplaires
ne sont jamais prêts, les anciens continuent de servir (`maxUnavailable: 0`), et Helm
revient à la révision précédente au bout de 5 minutes. Le job échoue volontairement, son
résumé montre `helm history` avec la révision `rolled back`, et la production n'est pas
touchée.

## Mise en route

1. Appliquer le socle à la main (nouveaux contextes de confiance, politique
   `runner-access`) :
   ```sh
   make login
   terraform -chdir=terraform/bootstrap init -backend-config="bucket=vae-plateforme-logistique-tfstate-<compte>"
   terraform -chdir=terraform/bootstrap apply
   ```
2. `make github-setup` (GitHub CLI connectée : `gh auth login`).
3. Environnement déjà en marche : `make config ENV=preprod` une fois, pour installer la
   clé du pipeline sur les serveurs (les environnements créés ensuite l'ont dès le
   démarrage, par cloud-init).
4. Pousser une branche, ouvrir une demande de fusion : les pipelines de contrôle et le
   plan commenté tournent.

## Preuves à conserver

- Pipeline infra : capture de la demande de fusion avec le plan commenté et les contrôles au vert ;
  capture de l'approbation de `preprod-infra`.
- Pipeline config : journal de l'exécution à blanc puis de l'exécution réelle (`changed=0` attendu au
  second passage) ; journal du pipeline platform (diff puis apply, aucune release
  modifiée au second passage).
- Pipeline app : exécution complète du pipeline app avec l'attente d'approbation de `prod` ; une
  exécution bloquée par Trivy si l'occasion se présente.
- Retour arrière : journal du déploiement *break-release* avec le retour arrière et `helm history`.

## Limites connues

- Les clés d'hôte SSH sont acceptées à la première connexion de chaque job (fichier
  `known_hosts` neuf sur un runner jetable), comme sur le poste après une recréation.
  Amélioration possible : publier les clés d'hôte par cloud-init dans les étiquettes ou la
  sortie console de l'instance, et les vérifier.
- Le compte `ubuntu` est partagé entre l'automatisation du poste et celle du pipeline ;
  les journaux sshd distinguent la clé utilisée.
- L'exécution à blanc d'Ansible n'est fiable que sur un environnement déjà configuré :
  certaines tâches dépendent du résultat d'étapes précédentes non exécutées en mode
  `--check`.
