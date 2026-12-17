# Ansible

Configuration des serveurs créés par `terraform/platform` (phase 2) : un playbook unique,
`site.yml`, durcit les serveurs puis installe un cluster Kubernetes hautement disponible
(trois nœuds de gestion derrière le répartiteur interne, trois nœuds de travail, un par
zone), avec Calico pour le réseau des pods, et prépare l'accès au cluster (kubeconfig du
poste, compte du pipeline platform).

Ansible s'arrête là : tout ce qui tourne dans le cluster (espaces de noms, sécurité,
Ingress, certificats, stockage, supervision) est installé ensuite par Helm, depuis
[`helm/platform`](../helm/platform/README.md) (`make platform`).

| Élément | Contenu |
| --- | --- |
| `inventories/<env>/aws_ec2.yml` | Inventaire dynamique : instances trouvées par leurs étiquettes `Project`, `Environment` et `Role` |
| `inventories/<env>/group_vars/all/connection.yml` | Accès SSH par rebond sur le bastion, fichier `known_hosts` par environnement |
| `roles/common` | Nom d'hôte, fuseau UTC, heure par Amazon Time Sync (chrony), paquets de base, comptes nominatifs |
| `roles/hardening` | SSH par clé seule, root et mots de passe refusés, fail2ban, pare-feu ufw, mises à jour de sécurité automatiques, auditd, paramètres noyau |
| `roles/containerd` | containerd 2 (dépôt Docker), modules et paramètres noyau de Kubernetes |
| `roles/kubernetes` | kubeadm, kubelet, kubectl 1.37 ; `kubeadm init` sur le premier nœud de gestion, jonction des deux autres puis des nœuds de travail ; chiffrement des Secrets dans etcd, journal d'audit de l'API, accès à ECR sans secret ; compte `platform-deployer` du pipeline platform |
| `roles/cni` | Calico 3.33 par l'opérateur Tigera, en VXLAN sans BGP (flux F9) |
| `inventories/<env>/group_vars/all/vault.yml` | Secrets chiffrés avec Ansible Vault |
| `vault.yml.example` | Modèle commenté du coffre, le même pour tous les environnements |
| `molecule/default`, `.ansible-lint` | Tests des rôles dans un conteneur, idempotence, analyse du code |
| `audit.yml` | Audit Lynis de tous les serveurs, avant et après durcissement |

## Prérequis sur le poste

Ansible ne fonctionne pas sous Windows : utiliser WSL (Ubuntu 24.04, Python 3.12).

```sh
sudo apt install python3-venv rsync          # rsync : utilisé par Molecule
python3 -m venv ~/.venvs/vae && . ~/.venvs/vae/bin/activate
make ansible-deps                            # ansible-core 2.21, collections, boto3, ansible-lint, Molecule
make vault-init ENV=preprod                  # une seule fois par environnement
```

Seul `ansible-core` est installé par pip ; les collections utilisées (`amazon.aws`,
`ansible.posix`, `community.general`, `community.docker`) viennent de `requirements.yml`,
à versions figées, et sont installées dans `ansible/.ansible/collections`.

`make vault-init` crée le mot de passe du coffre dans
`~/.config/vae-plateforme/vault-password` (hors du dépôt, à copier dans un gestionnaire
de mots de passe) et écrit `vault.yml` chiffré, qui peut être commité. Il contient :

| Secret | Usage |
| --- | --- |
| `vault_kubernetes_certificate_key` | Chiffre les certificats du plan de contrôle pendant la jonction des nœuds de gestion |
| `vault_kubernetes_secrets_encryption_key` | Chiffre les Secrets Kubernetes stockés dans etcd |
| `vault_sealed_secrets_tls_crt`, `vault_sealed_secrets_tls_key` | Clé de Sealed Secrets, la même dans chaque cluster recréé (phase 3, lue par `helm/platform`) |
| `vault_app_database_password`, `vault_app_api_write_token`, `vault_app_api_admin_token` | Secrets de l'application, scellés par `make app-seal` dans le chart Helm (phase 4) |
| `vault_grafana_admin_password` | Mot de passe du compte local `admin` de Grafana, gardé en secours si Cognito est injoignable, affiché par `make monitoring-access` et `make grafana` (phase 7, lu par `helm/platform`) |
| `vault_alertmanager_smtp_*` | Serveur SMTP d'Amazon SES, expéditeur, destinataire et identifiants des alertes (phase 7, lus par `helm/platform`). Non générés : copiés depuis la sortie `alert_smtp` de `terraform/bootstrap` à chaque `make vault-init` |
| `vault_monitoring_oidc_*` | Émetteur Amazon Cognito, page de connexion, identifiants et secrets des clients Grafana, Prometheus et Alertmanager de l'environnement (phase 7, lus par `helm/platform`). Non générés : copiés depuis la sortie `monitoring_oidc` de `terraform/bootstrap` à chaque `make vault-init` |
| `vault_oauth2_proxy_*_cookie_secret` | Clé de chiffrement du cookie de session de chaque oauth2-proxy, devant Prometheus et Alertmanager (phase 7) |

Relancer `make vault-init` sur un coffre existant n'ajoute que les secrets manquants
(par exemple la clé Sealed Secrets ou les secrets de l'application) et garde les autres.
Seuls les réglages SMTP des alertes et les clients Cognito sont recopiés à chaque fois
depuis le socle, pour suivre une rotation de la clé : le profil AWS doit être connecté
(`make login`).

Le jeton de jonction des nœuds n'est pas un secret stocké : le playbook en crée un valable
30 minutes à chaque exécution qui ajoute des nœuds.

## Cycle d'une session

```sh
make up ENV=preprod                 # Terraform (phase 1)
make inventory ENV=preprod          # preuve : ansible-inventory --graph
make audit ENV=preprod LABEL=before # preuve : Lynis sur des serveurs neufs
make config ENV=preprod             # configuration complète, chronométrée (.logs/)
make config ENV=preprod             # preuve : deuxième passage, changed=0 partout
make audit ENV=preprod LABEL=after  # preuve : Lynis après durcissement
make ssh ENV=preprod                # choisir un serveur dans la liste et s'y connecter
make tunnel ENV=preprod             # dans un second terminal :
source scripts/use-env.sh preprod   # KUBECONFIG du cluster preprod (README racine)
kubectl get nodes -o wide           # preuve : 
make platform ENV=preprod           # suite : composants du cluster par Helm (helm/platform)
make down ENV=preprod
```

Les journaux de `make config` et les rapports Lynis vont dans `.logs/` (ignoré par Git).

## Choix et écarts

- **Inventaire** : les noms d'hôtes sont les étiquettes `Name` ; les groupes `bastion`,
  `control_plane` et `worker` viennent de l'étiquette `Role`, `k8s_nodes` les regroupe.
  Le nom court (`control-plane-a`) sert de nom d'hôte et de nom de nœud Kubernetes.
- **Rebond SSH** : `ProxyCommand ssh -W` plutôt que `ProxyJump`, qui n'appliquerait pas
  les options `known_hosts` au bastion. Les clés d'hôte changent à chaque création :
  chaque environnement a son fichier `ansible/.ansible/known_hosts-<env>`, accepté à la
  première connexion puis vérifié, et vidé par `make down`.
- **Point d'entrée de l'API** : `api.<env>.vae-ambre-bertucci.eu`, enregistrement Route 53
  vers le répartiteur interne (ajouté à Terraform). Le nom est stable d'une session à
  l'autre et figure dans le certificat de l'API.
- **Comptes** : `ubuntu` reste le compte d'automatisation ; chaque administrateur a un
  compte nominatif sans mot de passe, pour que sudo et auditd tracent la personne.
- **Pare-feu local** : ufw refuse tout le trafic entrant sauf les ports F9 depuis le VPC
  et le trafic des pods ; le trafic routé vers les pods reste filtré par Calico et les
  NetworkPolicies (`helm/platform`). Désactivable par `hardening_firewall_enabled: false` si un
  conflit avec Calico apparaît.
- **Mises à jour automatiques** : sécurité seulement, sans redémarrage ; containerd et les
  paquets Kubernetes sont exclus et bloqués (`apt-mark hold`), mis à jour par procédure
  (mise à jour par procédure).
- **Calico** : VXLAN systématique (et non `VXLANCrossSubnet`) car seul UDP 4789 est ouvert
  entre les nœuds ; BGP désactivé. Les composants facultatifs (serveur d'API Calico,
  Goldmane, Whisker) ne sont pas installés, pour garder la mémoire des nœuds
  (t3.medium) aux charges du cluster.
- **Images privées** : le kubelet obtient les jetons ECR par `ecr-credential-provider` et le
  rôle IAM des nœuds ; aucun secret de registre dans le cluster.
- **Molecule** : un conteneur Ubuntu 24.04 avec systemd teste `common`, `hardening`,
  `containerd` et l'installation des paquets Kubernetes, puis l'idempotence. Le noyau,
  le pare-feu, auditd et la création du cluster ne sont pas testables en conteneur : les
  rôles les sautent et la preuve vient des serveurs réels (`make config` deux fois).
- **Accès du pipeline platform** : le compte de service `platform-deployer`
  (`kube-system`, administrateur du cluster) est créé par le rôle `kubernetes` et non par
  Helm, car il doit exister avant le premier passage de Helm. Il n'a pas de jeton
  permanent : le pipeline en demande un valable une heure (`scripts/ci/cluster-access.sh`).
