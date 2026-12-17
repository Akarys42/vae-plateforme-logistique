# Plateforme du cluster (Helm, phases 3 et 7)

Tout ce qui tourne dans le cluster, sauf l'application, est installé par Helm à partir
d'un seul fichier, [`helmfile.yaml.gotmpl`](helmfile.yaml.gotmpl) : espaces de noms et
sécurité, Ingress, certificats, stockage, secrets scellés, opérateur PostgreSQL et
supervision. [Helmfile](https://helmfile.readthedocs.io/) décrit les releases, leurs
versions, leurs valeurs par environnement et leur ordre.

Le partage des responsabilités :

| Outil | Responsabilité | Commande |
| --- | --- | --- |
| Terraform | Réseau, serveurs, répartiteurs, stockage AWS | `make up` |
| Ansible | Serveurs Linux (durcissement, comptes, mises à jour) et création du cluster : containerd, kubeadm, nœuds de gestion et de travail, Calico, accès au cluster | `make config` |
| Helm (helmfile) | Ressources du cluster : ce dossier | `make platform` |
| Helm (chart `logistics`) | Application | `make app-deploy` |

Calico reste dans Ansible : sans réseau de pods, les nœuds ne sont pas prêts et aucun
chart ne peut démarrer. Il fait partie de la création du cluster.

## Fichiers

| Fichier | Contenu |
| --- | --- |
| `helmfile.yaml.gotmpl` | Les releases : chart, version, espace de noms, ordre (`needs`), fichiers de valeurs |
| `environments/common.yaml` | Valeurs communes : région, plage des pods, NodePorts de l'Ingress |
| `environments/<env>.yaml` | Valeurs d'un environnement : plage du VPC, nom public de l'application, module de la sonde, noms publics des interfaces de supervision, émetteur des certificats |
| `environments/vault.yaml.gotmpl` | Secrets lus dans le coffre Ansible (voir plus bas) |
| `environments/ci-secrets.yaml` | Faux secrets, pour le rendu sans coffre (`make platform-lint`, demandes de fusion) |
| `values/<release>.yaml` | Valeurs de chaque release, commentées ; `.gotmpl` quand elles reprennent une valeur d'environnement |
| `charts/cluster-base` | Espaces de noms et Pod Security Standards, comptes de service et RBAC, NetworkPolicies, clé Sealed Secrets |
| `charts/cluster-issuers` | Émetteurs Let's Encrypt de cert-manager |
| `charts/monitoring-config` | Cibles de collecte, sonde externe, règles SLO et alertes, tableaux de bord ([supervision](../../docs/supervision.md)) |

Pour modifier un composant, on change son fichier `values/<release>.yaml` ou sa version
dans `helmfile.yaml.gotmpl`, puis `make platform-diff` montre l'effet avant
`make platform`.

## Ordre d'installation

Chaque release attend que celles dont elle a besoin (`needs`) soient prêtes (`--wait`) :

```
cluster-base ─┬─ aws-ebs-csi-driver, nginx-ingress, sealed-secrets, metrics-server
              ├─ cert-manager ─┬─ cluster-issuers
              │                └─ barman-cloud (avec cloudnative-pg)
              ├─ cloudnative-pg
              └─ kube-prometheus-stack, blackbox-exporter ── monitoring-config
                 kube-prometheus-stack ── oauth2-proxy-prometheus, oauth2-proxy-alertmanager
```

- **Espaces de noms d'abord** : `cluster-base` les crée avec leur niveau Pod Security ;
  helmfile ne crée jamais d'espace de noms (`createNamespace: false`), pour qu'ils aient
  tous leurs étiquettes de sécurité. Ils sont gardés si la release est désinstallée
  (`helm.sh/resource-policy: keep`).
- **CRD avant les ressources qui les utilisent** : les CRD arrivent avec leur chart
  (cert-manager avec `crds.enabled`, kube-prometheus-stack). Les ClusterIssuers, règles et
  tableaux de bord sont donc dans des releases séparées installées après. Au premier
  passage, leur type n'existe pas encore quand `helmfile` calcule les différences :
  `--skip-diff-validation-on-install` (dans `make platform` et le pipeline) saute ce
  contrôle pour les releases pas encore installées ; Helm vérifie quand même les types à
  l'installation.
- **Clé Sealed Secrets avant le contrôleur** : le Secret de la clé est dans
  `cluster-base`, installé avant `sealed-secrets` ; le contrôleur la trouve au démarrage
  au lieu d'en générer une.

## Secrets

Le coffre Ansible reste le seul endroit des secrets :
`ansible/inventories/<env>/group_vars/all/vault.yml` (`make vault-init`).
[`environments/vault.yaml.gotmpl`](environments/vault.yaml.gotmpl) le lit avec
`ansible-vault view`, au moment du rendu, avec le même mot de passe que `make config`
(`ANSIBLE_VAULT_PASSWORD_FILE`). Les valeurs en clair restent en mémoire :

| Secret du coffre | Release | Objet créé |
| --- | --- | --- |
| `vault_sealed_secrets_tls_crt`, `vault_sealed_secrets_tls_key` | `cluster-base` | Secret `sealed-secrets-key-vae` |
| `vault_grafana_admin_password` | `kube-prometheus-stack` | Secret `grafana` (compte `admin`) |
| `vault_alertmanager_smtp_*` | `kube-prometheus-stack` | Configuration d'Alertmanager (Secret) |
| `vault_monitoring_oidc_*` (émetteur, page de connexion, client Grafana) | `kube-prometheus-stack` | Connexion de Grafana à Amazon Cognito (Secret) |
| `vault_monitoring_oidc_*` (clients Prometheus et Alertmanager), `vault_oauth2_proxy_*_cookie_secret` | `oauth2-proxy-prometheus`, `oauth2-proxy-alertmanager` | Identifiants Cognito et clé du cookie de session (Secret) |

Les différences affichées par `make platform-diff`, `make platform` et le pipeline
masquent le contenu des Secrets (`--suppress-secrets`) : rien ne sort dans les journaux
publics. Les valeurs sont aussi dans l'historique des releases Helm, des Secrets du
cluster chiffrés dans etcd.

Pas de helm-secrets ni de SOPS : un deuxième outil de chiffrement doublerait les clés à
gérer pour les mêmes valeurs.

## Utilisation

Outils du poste (WSL) : Helm 4 (phase 4), Ansible (`ansible-vault`), puis :

```sh
make helm-deps                    # helmfile 1.9.0 et le greffon helm-diff, empreintes vérifiées
```

Cycle d'une session :

```sh
make up ENV=preprod               # Terraform
make config ENV=preprod           # Ansible : serveurs et cluster
make tunnel ENV=preprod           # dans un second terminal
make platform ENV=preprod         # Helm : composants du cluster (chronométré, .logs/)
make platform ENV=preprod         # second passage : aucune release modifiée
make platform-check ENV=preprod   # preuve : 
make app-deploy ENV=preprod       # application
```

Pour une seule release : `make platform ENV=preprod HELMFILE_ARGS="--selector name=kube-prometheus-stack"`.

`make platform-lint` rend toutes les releases sans cluster ni coffre (environnement `ci`)
et valide les manifestes avec kubeconform ; c'est le contrôle des demandes de fusion.

## Sécurité du cluster

### Espaces de noms, Pod Security Standards et RBAC

| Espace de noms | Niveau imposé | Contenu |
| --- | --- | --- |
| `app` | `restricted` | Front, API, base PostgreSQL (phases 4 et 5) |
| `ingress` | `restricted` | NGINX Ingress Controller |
| `monitoring` | `privileged` | Supervision (phase 7) : le node exporter lit l'hôte |
| `cert-manager`, `sealed-secrets`, `cnpg-system` | `restricted` | Composants du cluster, plugin Barman Cloud (phase 5) |
| `restore` | `restricted` | Restaurations de test de la base, isolées de l'application |

Les niveaux `audit` et `warn` sont `restricted` partout : un pod moins strict est signalé
même là où il est accepté. Le pilote EBS CSI est dans `kube-system`, car son composant de
nœud doit monter les volumes sur l'hôte.

Comptes de service :

| Compte | Espace | Droits | Créé par |
| --- | --- | --- | --- |
| `front`, `api` | `app` | Aucun droit sur l'API Kubernetes, pas de jeton dans les pods | `cluster-base` |
| `app-deployer` | `app` | Objets du chart de l'application dans `app` seulement ; ni NetworkPolicies, ni rôles, ni espace de noms (pipeline app) | `cluster-base` |
| `platform-deployer` | `kube-system` | Administrateur du cluster (pipeline platform) | Ansible, avec le cluster |

`platform-deployer` est créé par Ansible parce qu'il doit exister avant le premier
passage de Helm. Aucun des deux comptes de pipeline n'a de jeton stocké : le pipeline en
demande un valable une heure à chaque exécution (`scripts/ci/cluster-access.sh`).

### NetworkPolicies

Tout est refusé dans `app`, `ingress` et `restore` (entrée et sortie), puis seuls ces
flux sont ouverts :

| Flux | Source → destination | Port |
| --- | --- | --- |
| Résolution DNS | tous les pods → CoreDNS | 53 |
| F2 | Internet (répartiteur public) → contrôleur Ingress | 80, 443 |
| Routage | contrôleur Ingress → front, API, défi Let's Encrypt | 8080, 3000, 8089 |
| F7 | API → base PostgreSQL (`cnpg.io/cluster: logistics-db`) | 5432 |
| Réplication | instances PostgreSQL entre elles | 5432 |
| Supervision de la base | opérateur CloudNativePG → instances | 8000 |
| API Kubernetes | contrôleur Ingress, instances PostgreSQL → nœuds de gestion | 6443 |
| Sauvegardes (phase 5) | instances PostgreSQL → S3 | 443 |
| Identifiants du rôle IAM du nœud (phase 5) | instances PostgreSQL → métadonnées de l'instance `169.254.169.254` | 80 |
| Restauration de test | instances de `restore` : entre elles, opérateur, API Kubernetes, S3, métadonnées ; aucun client | 5432, 8000, 6443, 443, 80 |
| Mesures (phase 7) | `monitoring` → contrôleur, API, base | 9113, 3000, 9187 |
| Webhook de l'opérateur Prometheus (phase 7) | serveurs d'API (VPC, adresse de tunnel Calico) → opérateur | 10250 |

Dans `monitoring`, l'entrée est refusée sauf depuis l'espace lui-même et le contrôleur
Ingress ; la sortie reste ouverte pour que Prometheus collecte partout. Le chart de
l'application reprend les étiquettes `app.kubernetes.io/name: front|api` et les ports
8080 et 3000 (valeurs de [`charts/cluster-base/values.yaml`](charts/cluster-base/values.yaml)).

## Composants

| Composant | Version | Choix |
| --- | --- | --- |
| F5 NGINX Ingress Controller | 5.8.2 (chart 2.9.2) | Un pod par nœud de travail, NodePorts 30080 et 30443 cibles du répartiteur public, adresse cliente conservée |
| cert-manager | 1.21.3 (chart officiel) | Émetteurs `letsencrypt-staging` et `letsencrypt-production`, défi HTTP-01 ; CRD gardées si la release est supprimée |
| Pilote EBS CSI | 1.70.0 (chart 2.70.0) | StorageClass `gp3` par défaut : chiffrée, créée dans la zone du pod, extensible, étiquetée pour les instantanés quotidiens |
| Sealed Secrets | 0.41.2 (chart 2.22.0) | Clé fournie par le coffre Ansible, sans rotation automatique |
| CloudNativePG | 1.31.0 (chart 0.30.0) | Opérateur seul ; le cluster PostgreSQL est créé par le chart de l'application |
| Plugin Barman Cloud | 0.16.0 (chart 0.9.0) | Phase 5 : archivage des WAL et sauvegardes vers S3. L'archivage intégré à l'opérateur (`barmanObjectStore`) est retiré en 1.32 ; le plugin est la voie maintenue. Certificats mTLS avec l'opérateur fournis par cert-manager |
| metrics-server | 0.9.0 (chart 3.14.0) | Phase 4 : mesures CPU et mémoire des pods pour l'autoscaler de l'API ; deux exemplaires dans deux zones ; certificats des kubelets non vérifiés (`--kubelet-insecure-tls` : certificats autosignés, flux interne au VPC) |
| kube-prometheus-stack, blackbox exporter | chart 82.16.0, 12.1.1 | Phase 7, voir [supervision](../../docs/supervision.md) |
| oauth2-proxy | 7.15.6 (chart 10.7.4) | Phase 7 : connexion Amazon Cognito devant Prometheus et Alertmanager, une release par interface, deux exemplaires chacune ; voir [supervision](../../docs/supervision.md#accès-aux-interfaces-et-authentification-obj4-sec1-sec3-sec6) |

cert-manager (contrôleur, webhook, cainjector), Sealed Secrets, l'opérateur CloudNativePG
et le plugin Barman Cloud tournent à **un seul exemplaire** (mémoire des nœuds). Ils ne
sont pas sur le chemin des requêtes : leur perte retarde un renouvellement de certificat,
un déchiffrement de secret, une bascule ou une sauvegarde le temps que Kubernetes les
recrée sur un autre nœud, sans couper le service. Le contrôleur Ingress (un par nœud de
travail), le pilote EBS CSI et metrics-server ont deux exemplaires ou plus.

Les charts viennent des dépôts officiels de chaque projet, en version exacte. Le contrôle
SHA-256 des archives fait par l'ancien rôle Ansible n'est pas repris ; helmfile et
helm-diff restent vérifiés par empreinte (`scripts/install-helmfile.sh`).

Points d'attention :

- **Certificats** : une Ingress demande son certificat avec les annotations
  `cert-manager.io/cluster-issuer: letsencrypt-production` et
  `acme.cert-manager.io/http01-edit-in-place: "true"`. La seconde est indispensable avec
  le contrôleur F5 NGINX, qui refuse une deuxième Ingress pour le même nom d'hôte.
- **Limite de Let's Encrypt** : 5 certificats par semaine pour les mêmes noms. Comme
  l'environnement est recréé à chaque session, utiliser `letsencrypt-staging` au quotidien
  et la production pour les preuves.
- **Sealed Secrets** : la clé vient du coffre, donc un SealedSecret commité reste lisible
  après `make down` puis `make up`. Si la clé change dans le coffre sur un cluster qui
  tourne, redémarrer le contrôleur :
  `kubectl -n sealed-secrets rollout restart deployment/sealed-secrets-controller`.
- **Volumes** : les volumes EBS créés par le cluster ne sont pas connus de Terraform.
  `make down` les supprime après la destruction, avec leurs instantanés
  (`scripts/delete-volumes.sh`), et `make check` les signalerait s'il en restait
  (étiquette `Lifecycle=ephemeral`).

## Preuves (`make platform-check`)

```sh
make platform-check ENV=preprod                                     # émetteur de test
make platform-check ENV=preprod ISSUER=letsencrypt-production KEEP=true
# puis ouvrir https://check.preprod.vae-ambre-bertucci.eu dans un navigateur
```

Le script ([`scripts/platform-check.sh`](../../scripts/platform-check.sh)) passe par le
tunnel, crée des objets de test dans `app` et affiche quatre résultats : pod privilégié
refusé (Pod Security), connexion de l'API à une fausse base acceptée et celle d'un autre pod
refusée (NetworkPolicy), volume `gp3` chiffré avec son identifiant EBS et sa zone, et page HTTPS
servie avec son certificat Let's Encrypt (composants). Les objets sont supprimés à la fin, sauf
avec `KEEP=true` ; dans ce cas, relancer sans `KEEP` pour les supprimer. Le journal va
dans `.logs/`.
