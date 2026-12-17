# Dossier de conception : migration de la plateforme de suivi logistique en haute disponibilité

Ce dossier décrit l'architecture et les choix techniques qui répondent au [cahier des charges](REQUIREMENTS.md). Chaque décision renvoie aux références OBJ, BF, CT, SLO, HA, SEC et VOL de ce document.

## 1. Architecture d'ensemble

Chaque zone héberge un nœud de gestion, un nœud de travail et une instance PostgreSQL. La perte d'une zone laisse deux exemplaires de chaque composant et fait basculer le primaire vers une réplique.

## 2. Choix techniques

La plateforme repose sur Kubernetes installé sur des serveurs EC2, avec Terraform pour le cloud et Ansible pour les serveurs.

| Décision | Choix retenu | Alternative écartée | Raison | Réf. |
| --- | --- | --- | --- | --- |
| Hébergement | AWS, région Paris (eu-west-3), trois zones | Autre fournisseur ou région | Données personnelles en Europe, trois zones disponibles | CT1, HA2 |
| Infrastructure | Terraform | Scripts en ligne de commande | Description déclarative, reproductible, comparable avant application | BF1, CT4, OBJ2 |
| Configuration des serveurs | Ansible, un rôle par fonction | Scripts shell | Rejouable, lisible, versionné | BF2, CT4 |
| Composants du cluster | Helm, piloté par helmfile | Rôle Ansible appelant Helm et kubectl | Un outil par couche : Ansible pour les serveurs, Helm pour ce qui tourne dans le cluster. `helmfile diff` montre les changements avant application | BF3, CT4 |
| Plateforme de conteneurs | Kubernetes installé avec kubeadm sur EC2 | AWS EKS | Maîtrise de l'installation, du durcissement et du coût | BF3, HA6, CT2 |
| Base de données | PostgreSQL géré par CloudNativePG | RDS Multi-AZ | Réplication, bascule et sauvegarde vers S3 pilotées dans la plateforme. RDS serait plus simple à exploiter | BF5, HA7, HA8 |
| Répartition de charge | AWS Network Load Balancer en TCP, réparti sur les trois zones, TLS terminé dans l’Ingress | Application Load Balancer avec certificat ACM, ou répartiteur installé sur des instances | Service managé, sans serveur à maintenir ni point de défaillance unique. Les certificats restent gérés par cert-manager, sans certificat ACM | BF4, HA1 |
| Routage HTTP | F5 NGINX Ingress Controller (`nginx/kubernetes-ingress`) | Projet communautaire `ingress-nginx`, ou un répartiteur AWS par service | Un seul point d'entrée route le trafic vers le front et l'API. `ingress-nginx` est arrêté depuis mars 2026, sans correctifs de sécurité | BF4 |
| Certificats | cert-manager (Let's Encrypt) | Certificats gérés à la main | Certificats renouvelés automatiquement | BF4, SEC3 |
| Livraison | GitHub Actions, runners hébergés par GitHub, déploiement par le bastion | Runner auto-hébergé, ou API Kubernetes exposée à Internet | Aucun serveur de livraison à maintenir. L'API du cluster reste privée, atteinte par le bastion | BF7, SEC1, SEC2 |
| Accès de la chaîne à AWS | Fédération OIDC et rôles IAM par pipeline | Clés d'accès stockées dans GitHub | Aucune clé permanente à protéger | SEC4, SEC5 |
| Secrets | Ansible Vault et Sealed Secrets | Secrets en clair dans les fichiers | Secrets chiffrés dans le dépôt, déchiffrés seulement par la cible | SEC5 |
| Supervision | Prometheus, Alertmanager et Grafana (kube-prometheus-stack) | Zabbix | Standard de l'écosystème Kubernetes, tableaux de bord prêts à l'emploi | BF8, BF9, SLO3 |
| Accès aux interfaces de supervision | Publiées en HTTPS derrière Amazon Cognito (MFA) : Grafana en OIDC natif, oauth2-proxy devant Prometheus et Alertmanager | Accès par tunnel via le bastion | Consultation sans tunnel, comptes nominatifs, gratuit. L’administration des serveurs et du cluster reste au bastion | BF8, SEC2, SEC4 |

## 3. Infrastructure cloud

Terraform décrit tout le cloud en modules. Un workspace par environnement sépare la préproduction de la production.

### 3.1 Réseau

| Élément | Conception | Réf. |
| --- | --- | --- |
| Réseau privé virtuel | Un VPC, trois sous-réseaux publics et trois sous-réseaux privés, un de chaque par zone | HA2, SEC1 |
| Point d'entrée | Network Load Balancer public en TCP (ports 443 et 80), réparti sur les trois zones, vers les NodePorts de l’Ingress sur les nœuds de travail. Seul composant ouvert à Internet avec le bastion | BF4, SEC1 |
| API Kubernetes | Répartiteur interne sur le port 6443, joignable depuis le réseau privé uniquement | HA6, SEC1 |
| Accès sortant | Une passerelle NAT par zone en production, une seule en préproduction | HA1, CT2 |
| Filtrage | Groupes de sécurité en refus par défaut, flux limités à la matrice ci-dessous | SEC1 |

| Flux | Règle |
| --- | --- |
| Internet vers le répartiteur | HTTPS ; HTTP (port 80) seulement pour le défi Let’s Encrypt HTTP-01 et la redirection vers HTTPS |
| Répartiteur vers les nœuds de travail | Trafic applicatif de l'Ingress |
| Poste d'administration vers le bastion | SSH, adresses autorisées |
| Bastion vers les nœuds | SSH, administration |
| Pipeline GitHub vers le bastion | SSH, adresse du runner (`/32`) ajoutée au début de chaque job et retirée à la fin. Les plages publiées par GitHub dépassent la limite de 60 règles par groupe de sécurité |
| Bastion vers le répartiteur interne | Port 6443 |
| Entre nœuds du cluster | API 6443, etcd 2379-2380 (nœuds de gestion seulement), kubelet 10250, Calico VXLAN UDP 4789 et Typha 5473, node exporter 9100 |
| API vers la base de données | Port 5432, seule l'API y est autorisée (NetworkPolicy) |
| Nœuds vers Internet | Sortant via NAT : images, mises à jour, S3 |

### 3.2 Serveurs et stockage

| Composant | Quantité | Type | Réf. |
| --- | --- | --- | --- |
| Nœuds de gestion | 3, un par zone | t3.medium | HA6 |
| Nœuds de travail | 3, un par zone | t3.large | HA3, VOL1, VOL2 |
| Bastion | 1 | t3.small | SEC2 |
| Volumes de la base de données | 3 de 100 Go, chiffrés | EBS gp3, extensibles | VOL3, VOL4, SEC3 |
| Sauvegardes et état Terraform | 2 compartiments, chiffrés et versionnés | S3 | BF6, HA8 |
| Images de conteneurs | 1 registre privé | ECR | BF3 |

Les volumes de 100 Go couvrent les moins de 50 Go de la première année, avec la multiplication par 2 prévue sur deux ans.

## 4. Serveurs et plateforme de conteneurs

Terraform crée les instances vides, puis un playbook Ansible unique configure les serveurs et crée le cluster, jusqu’au réseau des pods. Helm, piloté par helmfile, installe ensuite tout ce qui tourne dans le cluster (4.2). Les secrets du playbook sont chiffrés avec Ansible Vault.

### 4.1 Rôles Ansible

| Rôle | Contenu | Réf. |
| --- | --- | --- |
| `common` | Utilisateurs, synchronisation de l'heure, paquets de base | BF2 |
| `hardening` | SSH par clé uniquement, root et mots de passe désactivés, fail2ban, pare-feu local, mises à jour de sécurité automatiques, auditd | SEC2, SEC6, OBJ4 |
| `containerd` | Moteur d'exécution des conteneurs | BF3 |
| `kubernetes` | Installation avec kubeadm : trois nœuds de gestion derrière le répartiteur interne, etcd empilé sur ces nœuds, puis ajout des nœuds de travail | HA6, HA1 |
| `cni` | Réseau des pods Calico en VXLAN, sans BGP (seul UDP 4789 est ouvert entre nœuds), sans les composants facultatifs. Refus par défaut entre composants via les NetworkPolicies | SEC1, SEC4 |

### 4.2 Composants du cluster (helmfile)

Le dossier `helm/platform` décrit dans un fichier helmfile les releases, leurs versions, leurs valeurs par environnement et leur ordre d’installation.

| Release | Contenu | Réf. |
| --- | --- | --- |
| `cluster-base` (chart local) | Espaces de noms, Pod Security Standards, RBAC, NetworkPolicies, clé Sealed Secrets | SEC1, SEC4 |
| `nginx-ingress` | F5 NGINX Ingress Controller en DaemonSet sur les nœuds de travail, NodePorts fixes cibles du répartiteur public | BF4 |
| `cert-manager`, `cluster-issuers` | Certificats Let’s Encrypt | BF4, SEC3 |
| `aws-ebs-csi-driver` | Volumes EBS chiffrés (classe `gp3`) | BF5, SEC3 |
| `sealed-secrets`, `metrics-server` | Secrets scellés, mesures pour l’autoscaler | SEC5, HA5 |
| `cloudnative-pg`, `barman-cloud` | Opérateur PostgreSQL et plugin de sauvegarde vers S3 | BF5, BF6, HA8 |
| `kube-prometheus-stack`, `blackbox-exporter`, `oauth2-proxy`, `monitoring-config` (chart local) | Supervision, sonde, accès aux interfaces, règles, alertes et tableaux de bord | BF8, BF9 |

### 4.3 Plateforme Kubernetes

| Sujet | Choix | Réf. |
| --- | --- | --- |
| Haute disponibilité | Trois nœuds de gestion, un par zone. Le quorum d'etcd subsiste après la perte d'une zone | HA2, HA6 |
| Droits | RBAC avec comptes de service dédiés, un par application et par pipeline | SEC4 |
| Isolation | Espaces de noms `app`, `ingress`, `monitoring`, Pod Security Standards restrictifs | SEC4 |
| Accès à l'API | Depuis le réseau privé uniquement, via le répartiteur interne | SEC1 |
| Mise à jour | Nœud par nœud avec évacuation (`drain`), procédure rejouée en préproduction avant la production | HA9 |

## 5. Application et données

### 5.1 Conteneurs

| Sujet | Conception | Réf. |
| --- | --- | --- |
| Images | Un Dockerfile multi-étapes par composant (front, API), image minimale, exécution sans privilèges, stockées dans ECR | BF3, SEC4 |
| Déploiement | Deux exemplaires au minimum par composant, répartis entre zones par des contraintes de topologie | HA3 |
| Santé | Sondes de vivacité et de disponibilité, redémarrage automatique, limites de ressources | HA4 |
| Charge | Ajustement automatique du nombre d'exemplaires de l'API selon l'usage du processeur | HA5, SLO2 |
| Maintenance | Un budget d'interruption (PodDisruptionBudget) garde au moins un exemplaire pendant les évacuations de nœuds | HA9 |
| Mise à jour | Mise à jour progressive sans retrait d'exemplaire avant que le suivant soit prêt, retour arrière automatique en cas d'échec | HA9, OBJ3 |

### 5.2 Base de données

L'opérateur CloudNativePG gère un cluster PostgreSQL de trois instances, une par zone, avec un primaire et deux répliques. Il promeut une réplique si le primaire disparaît, sans intervention manuelle. La réplication est synchrone vers au moins une réplique, pour que la perte du primaire n'entraîne aucune perte de transaction validée. Chaque instance dispose de son volume EBS chiffré.

### 5.3 Sauvegarde et restauration

| Donnée | Mécanisme | Objectif | Réf. |
| --- | --- | --- | --- |
| Transactions de la base | Archivage continu des journaux vers S3 par le plugin Barman Cloud de CloudNativePG, au plus 2 minutes après l’écriture (archive\_timeout) | Perte de données inférieure à 5 minutes | HA8, SLO4 |
| Base complète | Sauvegarde quotidienne vers S3, chiffrée, conservée 30 jours | Restauration à un instant donné | BF6, HA8 |
| Volumes | Instantanés EBS planifiés | Seconde protection | BF6 |
| Restauration | Test mensuel dans un environnement isolé, durée mesurée | Remise en service en moins de 30 minutes | SLO5, OBJ5 |

## 6. Chaîne de livraison

Quatre pipelines GitHub Actions couvrent l'infrastructure, la configuration des serveurs, les composants du cluster et l'application. Deux contrôles complètent la chaîne : `lint` (actionlint et shellcheck du code des pipelines) et `gitleaks` (détection de secrets). Toutes les étapes tournent sur des runners hébergés par GitHub. Les étapes qui n'appellent que l'API AWS (Terraform, ECR) utilisent directement la fédération OIDC. Les étapes qui touchent les serveurs ou le cluster (Ansible, Helm) passent par le bastion : le pipeline s'y connecte en SSH, puis atteint les nœuds par rebond et l'API Kubernetes, qui n'est pas exposée, par tunnel.

| Pipeline | Déclencheur | Étapes | Réf. |
| --- | --- | --- | --- |
| `infra` | Demande de fusion puis fusion sur `main`, dossier `terraform/` | Formatage, validation, analyse de sécurité du code, `plan` commenté dans la demande, `apply` après approbation | BF1, CT4, OBJ2 |
| `config` | Demande de fusion puis fusion sur `main`, dossier `ansible/` | Analyse du code, contrôle de syntaxe, exécution à blanc, puis exécution réelle | BF2, CT4 |
| `platform` | Demande de fusion puis fusion sur `main`, dossier `helm/platform/` | Contrôle des charts et des règles, `helmfile diff`, puis `helmfile apply` en préproduction, approbation, production | BF3, CT4 |
| `app` | Envoi de code, demande de fusion, étiquette | Tests, construction de l'image, analyse Trivy bloquante sur vulnérabilité critique, envoi vers ECR, déploiement en préproduction, approbation manuelle, déploiement en production | BF7, OBJ3, OBJ4, HA9 |

## 7. Sécurité

| Réf. | Mesure retenue |
| --- | --- |
| SEC1 | Nœuds en sous-réseaux privés sans adresse publique. Seuls le répartiteur et le bastion sont exposés. Les interfaces de supervision passent par le même répartiteur, derrière Amazon Cognito (MFA). Groupes de sécurité en refus par défaut, NetworkPolicies entre composants |
| SEC2 | Administration par le bastion uniquement, SSH par clé, adresses sources limitées aux administrateurs et à l’adresse du runner GitHub, ajoutée le temps du job, fail2ban |
| SEC3 | HTTPS avec certificats Let's Encrypt renouvelés automatiquement, volumes EBS et compartiments S3 chiffrés |
| SEC4 | Rôles IAM distincts par pipeline, RBAC Kubernetes, comptes de service dédiés, conteneurs sans privilèges |
| SEC5 | Ansible Vault et Sealed Secrets, authentification OIDC sans clé permanente, détection de secrets avec Gitleaks |
| SEC6 | Journaux d'audit système (auditd), journalisation des appels AWS (CloudTrail), journaux d'accès de l'Ingress |

L'objectif OBJ4 est vérifié par deux analyses automatiques : Lynis sur les serveurs et Trivy sur les images.

## 8. Supervision et statistiques de service

La pile kube-prometheus-stack tourne dans l'espace de noms `monitoring`, avec deux exemplaires de Prometheus et de Grafana et trois d'Alertmanager, répartis sur les zones. Elle collecte les mesures des serveurs, de Kubernetes (serveurs d’API, kubelets, kube-state-metrics, CoreDNS), de l'Ingress, de l'API et de PostgreSQL. L’ordonnanceur, le gestionnaire de contrôleurs, etcd et kube-proxy ne sont pas collectés, car kubeadm n’expose leurs mesures que sur 127.0.0.1 ; le bastion, qui ne porte aucun service, n’est pas supervisé. Une sonde (blackbox exporter, deux exemplaires dans le cluster) interroge l’adresse publique de l'application toutes les 30 secondes, en sortant par la NAT et en revenant par le répartiteur public. Une sonde hébergée hors de la plateforme la compléterait en production, car une panne totale du cluster coupe aussi celle-ci.

Grafana, Prometheus et Alertmanager sont publiés en HTTPS derrière Amazon Cognito (MFA obligatoire) : Grafana en OIDC natif avec des rôles par groupe, oauth2-proxy devant Prometheus et Alertmanager. Seul le groupe `admins` accède à Alertmanager, qui permet de poser des silences.

### 8.1 Tableaux de bord Grafana

| Tableau de bord | Contenu | Réf. |
| --- | --- | --- |
| Disponibilité et objectifs | Disponibilité du mois, marge restante pour tenir 99,9 % | SLO1 |
| Application | Requêtes par seconde, temps de réponse (médian, 95e et 99e centiles), taux d'erreurs | SLO2, BF8 |
| Base de données | Connexions, retard de réplication, volume, instance primaire | HA7, SLO4, VOL3 |
| Infrastructure | Processeur, mémoire, disque et réseau par serveur | BF8, VOL1, VOL2 |
| Plateforme de conteneurs | Exemplaires prêts, redémarrages, nœuds prêts | HA2, HA4 |
| Statistiques métier | Colis créés, mouvements, suivis consultés et introuvables, colis en cours d’acheminement, délai de livraison, accès aux données personnelles, mouvements refusés | BF8, CT1 |

### 8.2 Alertes

Alertmanager notifie par e-mail. Chaque alerte critique renvoie à une fiche de procédure.

| Alerte | Seuil | Gravité | Réf. |
| --- | --- | --- | --- |
| Application injoignable | Sonde en échec pendant 1 minute | Critique | SLO1, SLO3 |
| Temps de réponse de l'API | 95e centile supérieur à 500 ms pendant 5 minutes | Avertissement | SLO2 |
| Taux d'erreurs 5xx | Supérieur à 2 % pendant 5 minutes | Critique | BF8 |
| Nœud indisponible | Plus de 2 minutes | Critique | HA2 |
| Retard de réplication | Supérieur à 30 secondes | Avertissement | HA7 |
| Échec de sauvegarde | Aucune sauvegarde réussie depuis 24 heures | Critique | HA8, SLO4 |
| Espace disque | Utilisation supérieure à 80 % | Avertissement | VOL3 |
| Certificat TLS | Expiration dans moins de 14 jours | Avertissement | SEC3 |
