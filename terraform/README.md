# Terraform

| Pile | Cycle | Rôle |
| --- | --- | --- |
| `bootstrap/` | socle, permanent | État Terraform, fédération OIDC, rôles des pipelines, SES et identifiants SMTP des alertes, registre ECR, Amazon Cognito (connexion aux interfaces de supervision) |
| `platform/`  | éphémère | Réseau, sécurité, serveurs, répartiteurs, stockage d'un environnement |

## Amorçage du socle

```sh
cd terraform/bootstrap
cp terraform.tfvars.example terraform.tfvars      # renseigner alert_email et monitoring_users
mv backend.tf backend.tf.disabled                 # garder l'état local le temps de configurer le bucket S3
aws sso login --profile vae-admin
export AWS_PROFILE=vae-admin
terraform init
terraform apply
```

Puis rapatrier l'état du socle dans le compartiment qu'il vient de créer :

```sh
export STATE_BUCKET=$(terraform output -raw state_bucket)
mv backend.tf.disabled backend.tf
terraform init -migrate-state -backend-config="bucket=$STATE_BUCKET"
rm terraform.tfstate terraform.tfstate.backup
```

Après l'apply :

- créer les environnements GitHub que les rôles des pipelines exigent : `make github-setup`
  ([chaîne de livraison](../docs/pipelines.md)) ;

- cliquer le lien de confirmation SES reçu à l'adresse des alertes ;
- copier les réglages SMTP des alertes (utilisateur IAM `…-alert-smtp`, phase 7) et les
  clients Cognito de la supervision dans le coffre de chaque environnement :
  `make vault-init ENV=preprod`, puis `ENV=prod` ;
- chaque compte de `monitoring_users` reçoit de Cognito un mot de passe temporaire, à
  changer à la première connexion avec l'enrôlement d'une application TOTP
  ([supervision](../docs/supervision.md#accès-aux-interfaces-et-authentification-obj4-sec1-sec3-sec6)) ;
- vérifier `terraform output ses_domain_verified` (DKIM validé en quelques minutes, 72 h au plus).

Le registre ECR (`vae/api`, `vae/front`) fait partie du socle : les images survivent à la
destruction des environnements. Seul le stockage est facturé (environ 0,10 USD par Go et
par mois), limité aux 10 dernières images par dépôt.

Le groupe d'utilisateurs Cognito (`cognito.tf`) est lui aussi dans le socle : gratuit
(plan Lite), il garde les comptes et leurs appareils MFA d'une session à l'autre. Chaque
environnement y a ses clients (Grafana, Prometheus, Alertmanager), lus par
`make vault-init` (sortie `monitoring_oidc`).

## Environnements (`platform/`)

Un seul code, un workspace par environnement (`preprod`, `prod`), un fichier de variables
par environnement dans `platform/environments/`. Les valeurs du dossier de conception sont
en commentaire à côté des valeurs réduites, et `environments/design.tfvars.example` permet
de déployer le dimensionnement complet.

| Module | Contenu |
| --- | --- |
| `network` | VPC, 3 sous-réseaux publics et 3 privés, passerelle Internet, NAT unique ou une par zone, tables de routage, point de terminaison S3 |
| `security` | Groupes de sécurité en refus par défaut, une règle par flux de la [matrice](../docs/matrice-flux.md) |
| `compute` | 3 nœuds de gestion, 3 nœuds de travail (un par zone), bastion, clé SSH, rôle IAM des nœuds |
| `load_balancing` | NLB public (443, 80) vers l'Ingress, NLB interne 6443 vers l'API, enregistrements DNS |
| `storage` | Compartiment S3 des sauvegardes, politique d'instantanés EBS quotidiens |

La pile crée aussi `bastion.<env>.vae-ambre-bertucci.eu` et `api.<env>.vae-ambre-bertucci.eu`
(répartiteur interne de l'API, utilisé par kubeadm en phase 2), ainsi que les noms publics
de `public_hostnames` (application et interfaces de supervision).

| Variable | Préproduction | Production | Dossier de conception |
| --- | --- | --- | --- |
| `control_plane_instance_type` | t3.medium | t3.medium | t3.medium |
| `worker_instance_type` | t3.medium | t3.medium | t3.large |
| `bastion_instance_type` | t3.small | t3.small | t3.nano |
| `nat_gateway_per_az` | `false` (une NAT) | `false` (une NAT) | une NAT en préproduction, une par zone en production |
| `allow_bastion_access_from_any_ip` | `true` | `false` | adresses des administrateurs seulement |

Les deux environnements ont les mêmes tailles (OBJ7). Elles s'écartent du dossier de
conception pour les nœuds de travail (t3.medium au lieu de t3.large) et pour le bastion
(t3.small au lieu de t3.nano). `allow_bastion_access_from_any_ip = true` ouvre le SSH du
bastion à toute adresse (règle `bastion-ssh-admin`, `0.0.0.0/0`) au lieu des seules
adresses de `admin_cidrs` : voir le flux F3 de la [matrice](../docs/matrice-flux.md).

> **Option propre à la VAE.** `allow_bastion_access_from_any_ip` n'existe que dans le cadre
> de cette VAE : elle permet d'accéder à l'infrastructure depuis la salle d'examen, dont
> l'adresse publique n'est pas connue à l'avance. Elle n'existerait pas en situation réelle,
> où le SSH du bastion reste limité aux adresses des administrateurs (`admin_cidrs`, SEC2).

### Prérequis sur le poste

- Terraform 1.10 ou plus récent, AWS CLI, `make`, `curl`.
- Une clé SSH dédiée : `ssh-keygen -t ed25519 -f ~/.ssh/vae-plateforme`. Sa partie publique
  est installée sur toutes les instances ; la partie privée ne quitte pas le poste.

### Cycle d'une session

```sh
make login
make up ENV=preprod        # plan, confirmation, création chronométrée (journal dans .logs/)
make config ENV=preprod    # serveurs et cluster Kubernetes (phase 2, voir ansible/README.md)
make platform ENV=preprod  # composants du cluster par Helm, tunnel ouvert (voir helm/platform/README.md)
# ... travail ...
make down ENV=preprod      # destruction, puis make check
```

`make up` autorise sur le bastion la seule adresse publique du poste au moment de la
création. Si elle change en cours de session, relancer `make up` met la règle à jour.
Exception : quand `allow_bastion_access_from_any_ip` vaut `true` (préproduction
actuellement), le bastion accepte le SSH de toute adresse.

Accès aux nœuds par rebond : `terraform -chdir=terraform/platform output -raw ssh_config`
donne le bloc à ajouter à `~/.ssh/config`.

### Vérifications sans AWS

```sh
make test   # terraform test avec un fournisseur AWS simulé : rien n'est créé
make lint   # terraform fmt, validate et Checkov (pip install checkov)
```

Les contrôles Checkov écartés sont listés et justifiés dans `platform/.checkov.yaml`
(coût, environnements éphémères, faux positifs).

### Ordre de grandeur du coût

Préproduction complète : environ 0,45 USD par heure (6 × t3.medium, 1 × t3.small, une NAT,
deux NLB, cinq adresses IPv4 publiques, environ 130 Go de volumes gp3, hors volumes créés
par le cluster), soit environ 1,80 USD pour une session de 4 heures. La production a les
mêmes tailles, donc le même coût horaire. Estimations au tarif public de la région Paris,
à vérifier sur la facture du mois.

## Conventions pour les piles suivantes

- Backend S3 du même compartiment, `use_lockfile = true`, `workspace_key_prefix = "env"` et
  clés sous `env/` : les rôles des pipelines n'ont accès qu'à ce préfixe, jamais à
  l'état du socle.
- Étiquette `Lifecycle = "ephemeral"` sur toutes les ressources détruites entre les sessions.
- Rôles et profils d'instance IAM créés sous le chemin `/vae/`, compartiments nommés
  `vae-plateforme-logistique-env-*` : ce sont les seuls que le rôle `infra-apply` peut gérer.
