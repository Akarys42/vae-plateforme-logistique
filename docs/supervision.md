# Supervision et indicateurs de service (phase 7)

La supervision tourne dans le cluster, dans l'espace de noms `monitoring`, installée par
Helm avec les autres composants du cluster (`make platform`, [helm/platform](../helm/platform/README.md)). Elle mesure les serveurs, Kubernetes,
l'Ingress, l'API et PostgreSQL, interroge l'application depuis l'extérieur toutes les
30 secondes, calcule les indicateurs de service et envoie les alertes par e-mail avec
Amazon SES. Tout est décrit en code : releases versionnées dans
[`helm/platform/helmfile.yaml.gotmpl`](../helm/platform/helmfile.yaml.gotmpl), valeurs dans
[`helm/platform/values/`](../helm/platform/values), règles, alertes et tableaux de bord dans
le chart [`monitoring-config`](../helm/platform/charts/monitoring-config).

## Composants et haute disponibilité (HA1)

| Composant | Version | Exemplaires | Répartition |
| --- | --- | --- | --- |
| Prometheus | Opérateur 0.89.0 (kube-prometheus-stack 82.16.0) | 2 | Anti-affinité stricte par zone : deux zones différentes |
| Alertmanager | 0.31.1 | 3 | Une zone chacun, en grappe : une alerte n'est envoyée qu'une fois |
| Grafana | 12.4.2 | 2 | Contrainte de répartition par zone, sans état (tout est provisionné) |
| Blackbox exporter | 0.30.0 (chart 12.1.1) | 2 | Contrainte de répartition par zone |
| node exporter | chart du même paquet | 1 par nœud Kubernetes | DaemonSet, y compris sur les nœuds de gestion |
| kube-state-metrics | 2.18.0 | 1 | Recréé ailleurs en cas de perte ; les alertes critiques n'en dépendent pas |

Chaque Prometheus collecte tout et évalue toutes les règles : la perte de l'un ne coupe ni
les mesures ni les alertes. Les budgets de perturbation (`PodDisruptionBudget`) gardent au
moins un Prometheus, un Grafana et deux Alertmanager pendant une évacuation de nœud
(mise à jour par procédure).

Les charts viennent du dépôt officiel `prometheus-community`, en version exacte. Aucune
valeur secrète n'est commitée : le mot de passe de Grafana et la configuration
d'Alertmanager (identifiants SMTP, destinataire) sont lus dans le coffre Ansible au moment
du déploiement et stockés dans des Secrets. Le pipeline platform peut donc afficher ses
différences (`helmfile diff --suppress-secrets`) dans un dépôt public : le contenu des
Secrets n'y apparaît pas.

## Mesures collectées (BF8)

| Domaine | Source | Cible Prometheus | Flux ouvert |
| --- | --- | --- | --- |
| Serveurs | node exporter (processeur, mémoire, disques, réseau) | `node-exporter` | TCP 9100 entre nœuds (F9, phase 1) |
| Kubernetes | serveurs d'API, kubelets et cAdvisor, kube-state-metrics, CoreDNS | `apiserver`, `kubelet`, `kube-state-metrics`, `coredns` | 6443, 10250 (F9) |
| Ingress | F5 NGINX Ingress Controller, port 9113 | `monitoring/ingress-controller` (PodMonitor de `monitoring-config`) | NetworkPolicy `controller-from-load-balancer` (phase 3) |
| API | `/metrics` : histogramme des requêtes par route et code, statistiques métier (voir plus bas) | `api` (ServiceMonitor du chart) | NetworkPolicy `api-from-ingress` (phase 3) |
| PostgreSQL | exporteur de chaque instance CloudNativePG, port 9187 : rôle, connexions, retard, taille, archivage, dernière sauvegarde (plugin Barman Cloud) | `app/logistics-db` (PodMonitor du chart) | NetworkPolicy `database` (phase 3) |
| Sonde externe | blackbox exporter, `https://<hôte>/api/healthz` toutes les 30 s | `probe/monitoring/application` | Sortie par la NAT, entrée par le répartiteur public |

La sonde suit le chemin d'un utilisateur : DNS, répartiteur public, contrôleur Ingress,
une réplique de l'API et la base (la route `/api/healthz`, ajoutée à l'API pour cette
phase, interroge la base). En préproduction, le certificat Let's Encrypt de test n'est pas
reconnu : la sonde y vérifie HTTPS et la date d'expiration, pas l'émetteur (`probeModule`
dans `helm/platform/environments/<env>.yaml`). Les appels de la sonde ne sont pas comptés
dans les mesures de requêtes de l'API, qui restent celles des utilisateurs.

L'ordonnanceur, le gestionnaire de contrôleurs, etcd et kube-proxy ne publient leurs
mesures que sur `127.0.0.1` avec kubeadm : leur collecte est désactivée plutôt que de les
exposer sur le réseau. Le bastion n'est pas supervisé (aucune charge, accès tracés par
auditd) : voir les écarts.

## Indicateurs de service (C9)

Les règles d'enregistrement sont dans
[`files/rules/slo.yaml`](../helm/platform/charts/monitoring-config/files/rules/slo.yaml). Elles sont
vérifiées et testées hors ligne par `make lint-monitoring` et par le pipeline platform :
`promtool check rules`, puis `promtool test rules` sur des séries synthétiques
([`tests.yaml`](../helm/platform/charts/monitoring-config/files/rules/tests.yaml)).

| Réf. | Indicateur | Objectif | Série Prometheus | Calcul |
| --- | --- | --- | --- | --- |
| SLO1 | Disponibilité mensuelle | 99,9 % | `slo:probe_success:ratio_rate30d` | Part des sondes externes réussies sur 30 jours |
| SLO1 | Marge d'erreur restante | ≥ 0 | `slo:error_budget:remaining_ratio`, `…_seconds` | `1 − (1 − disponibilité) / 0,001` ; 43 min 12 s autorisées sur 30 jours |
| SLO1 | Vitesse de consommation | < 1 | `slo:error_budget:burn_rate1h` | Indisponibilité de la dernière heure rapportée à 0,1 % |
| SLO2 | 95e centile du temps de réponse | < 500 ms | `slo:api_request_duration_seconds:p95_5m` | `histogram_quantile(0.95, …)` sur 5 minutes, toutes répliques |
| SLO2 | Requêtes servies dans l'objectif | ≥ 95 % | `slo:api_requests_fast:ratio_rate5m`, `…_rate30d` | Seau `le="0.5"` rapporté au total |
| BF8 | Taux d'erreurs | < 2 % | `slo:api_requests_errors:ratio_rate5m`, `…_rate30d` | Réponses 5xx rapportées au total |
| BF8 | Débit | 50 req/s en pointe (VOL2) | `slo:api_requests:rate5m` | Toutes répliques |
| SLO3 | Délai de détection | < 2 min | mesuré par `make alert-test` | Panne → e-mail reçu |

La disponibilité vient de la sonde et non des compteurs de l'API : quand plus rien ne
répond, aucune requête n'est comptée, alors que la sonde échoue. L'environnement vivant le
temps d'une session, la fenêtre de 30 jours couvre en pratique la durée de vie de
l'environnement ; Prometheus garde 2 jours d'historique.

## Tableaux de bord

Les cinq tableaux du dossier de conception, plus un tableau « Statistiques métier », sont des fichiers JSON versionnés
([`files/dashboards/`](../helm/platform/charts/monitoring-config/files/dashboards)), chargés par Grafana
dans le dossier « VAE ». Ils ne sont pas modifiables dans l'interface : un changement passe
par une demande de fusion. Les tableaux fournis par kube-prometheus-stack restent
disponibles dans le dossier « General ».

| Tableau | Contenu | Réf. |
| --- | --- | --- |
| Disponibilité et objectifs | Disponibilité sur 30 jours, objectif, marge restante en part et en durée, vitesse de consommation, résultat et durée de la sonde par étape, expiration du certificat, alertes en cours | SLO1 |
| Application | Requêtes par seconde, temps de réponse (médiane, 95e et 99e centiles) avec la ligne des 500 ms, taux d'erreurs avec la ligne des 2 %, requêtes par route et code, exemplaires de l'API et autoscaler, requêtes et connexions de l'Ingress | SLO2, BF8 |
| Base de données | Instance primaire, instances en service, retard de réplication, connexions, taille de la base, remplissage des volumes, dernier archivage WAL, âge de la dernière sauvegarde | HA7, SLO4, VOL3 |
| Infrastructure | Processeur, mémoire, disque système, réseau et charge par serveur | BF8, VOL1, VOL2 |
| Plateforme de conteneurs | Nœuds prêts, exemplaires prêts par déploiement, redémarrages, pods en attente, pods de l'application par nœud | HA2, HA4 |
| Statistiques métier | Colis créés, mouvements et suivis consultés sur 24 h, colis en cours d'acheminement, délai médian de livraison, part des suivis introuvables ; courbes par statut, colis en base par statut, changements de statut, délai de livraison (médiane, 90e centile), accès aux données personnelles, mouvements refusés | C9, CT1 |

### Statistiques métier de l'API

En plus des mesures techniques, l'API compte ce qui se passe pour les colis. Les mesures
sont exposées sur le même `/metrics`, déjà collecté par le ServiceMonitor `api` : aucune
cible ni aucun flux supplémentaire. Les étiquettes restent en nombre borné (5 statuts) :
jamais de numéro de suivi, de ville ni de destinataire, pour ne pas créer une série par
colis et ne pas exposer de données personnelles à Prometheus (CT1).

| Mesure | Type | Étiquettes | Ce qu'elle compte |
| --- | --- | --- | --- |
| `logistics_parcels_created_total` | compteur | | Colis créés (`POST /api/parcels`) |
| `logistics_parcel_events_total` | compteur | `status` | Mouvements enregistrés (scans), par nouveau statut |
| `logistics_parcel_status_transitions_total` | compteur | `from`, `to` | Changements de statut ; un scan qui répète le statut courant n'en est pas un |
| `logistics_parcel_events_rejected_total` | compteur | `reason` | Mouvements refusés : numéro de suivi inconnu (`unknown_parcel`) |
| `logistics_parcel_lookups_total` | compteur | `result`, `status` | Consultations publiques du suivi : trouvé (avec le statut lu) ou introuvable |
| `logistics_parcel_delivery_duration_seconds` | histogramme | | Délai entre la création et la livraison, mesuré au passage au statut `delivered` (seaux de 10 s à 14 jours) |
| `logistics_personal_data_reads_total` | compteur | `operation` | Requêtes d'administration ayant renvoyé des données personnelles : liste ou détail (SEC4) |
| `logistics_parcels` | jauge | `status` | Colis en base par statut courant |

Les compteurs sont tenus par chaque réplique de l'API et additionnés par Prometheus
(`sum(rate(...))`) ; ils repartent de zéro au redémarrage d'un pod, ce que `rate()` et
`increase()` absorbent. Chaque valeur d'étiquette connue démarre à 0, pour que le tableau
affiche 0 plutôt que « pas de données ». La jauge `logistics_parcels` est lue dans
PostgreSQL au moment de la collecte (`SELECT status, count(*) … GROUP BY status`, index
`parcels_status_idx`), gardée 15 secondes et limitée à 2 secondes : si la base ne répond
pas, la jauge disparaît mais `/metrics` reste servi. Toutes les répliques donnent le même
chiffre ; le tableau en prend le maximum. `make traffic` alimente ces mesures sans
utilisateurs réels.

## Accès aux interfaces et authentification (OBJ4, SEC1, SEC3, SEC6)

Grafana, Prometheus et Alertmanager sont publiés en HTTPS par le contrôleur Ingress, chacun
avec son certificat Let's Encrypt (émetteur de test en préproduction, de production en
production) :

| Interface | Préproduction | Production |
| --- | --- | --- |
| Grafana | `https://grafana.preprod.vae-ambre-bertucci.eu` | `https://grafana.vae-ambre-bertucci.eu` |
| Prometheus | `https://prometheus.preprod.vae-ambre-bertucci.eu` | `https://prometheus.vae-ambre-bertucci.eu` |
| Alertmanager | `https://alertmanager.preprod.vae-ambre-bertucci.eu` | `https://alertmanager.vae-ambre-bertucci.eu` |

Les noms DNS sont créés par `terraform/platform` (`public_hostnames` : enregistrement
générique `*.preprod` en préproduction, un enregistrement par nom en production).

Toutes les connexions passent par **Amazon Cognito** : un groupe d'utilisateurs unique dans
le socle (`terraform/bootstrap/cognito.tf`), gratuit (plan Lite, 10 000 utilisateurs actifs
par mois sans limite de durée) et conservé entre les sessions avec les comptes et leur MFA.
Les comptes sont créés par Terraform seulement (`monitoring_users`), sans inscription
libre ; Cognito envoie un mot de passe temporaire, changé à la première connexion avec
l'enrôlement d'une application TOTP, obligatoire.

| Interface | Mécanisme | Groupes autorisés |
| --- | --- | --- |
| Grafana | Connexion OIDC native (`auth.generic_oauth`), rôle donné par le groupe | `admins` (Admin), `viewers` (Viewer) |
| Prometheus | oauth2-proxy devant le service (aucune authentification intégrée) | `admins`, `viewers` |
| Alertmanager | oauth2-proxy devant le service (silences possibles : administrateurs seulement) | `admins` |

Chaque oauth2-proxy (2 exemplaires, environ 20 Mo chacun) renvoie le navigateur vers la
page de connexion Cognito, vérifie les groupes du jeton d'identité, puis transmet la
requête ; la session est un cookie chiffré (clé du coffre), sans stockage. Les secrets des
clients Cognito sont recopiés dans le coffre par `make vault-init`, comme les réglages SES.
Les services internes (Grafana vers Prometheus, Prometheus vers Alertmanager, sondes)
restent dans le cluster et ne passent pas par l'authentification.

Grafana, lui, garde ses sessions dans la base SQLite locale de chacun de ses 2 exemplaires :
une session ouverte sur l'un est inconnue de l'autre. L'Ingress de Grafana envoie donc
toujours un même client vers le même exemplaire (`nginx.org/lb-method` : hachage cohérent
de l'adresse cliente, conservée par `externalTrafficPolicy: Local`) ; le contrôleur F5
NGINX libre n'a pas de cookie d'affinité. Si un exemplaire tombe, ses utilisateurs se
reconnectent simplement par Cognito.

Les interfaces passent par le même point d'entrée que l'application (répartiteur public,
contrôleur Ingress) : aucun serveur ni port supplémentaire n'est ouvert (SEC1). Chaque
connexion est tracée : journaux d'accès du contrôleur Ingress et journaux d'oauth2-proxy,
qui nomment l'utilisateur (SEC6).

Les e-mails d'alerte pointent vers l'adresse publique d'Alertmanager (`externalUrl`) et les
liens « Source » des alertes vers celle de Prometheus : ils mènent à la page de connexion
Cognito puis à l'alerte.

`make monitoring-access ENV=<env>` affiche les adresses et le mot de passe du compte local
`admin` de Grafana, gardé en secours si Cognito est injoignable. Sans Ingress ni Cognito,
`make grafana`, `make prometheus` et `make alertmanager` ouvrent toujours les interfaces sur
`localhost` par le tunnel SSH et l'API Kubernetes.

## Alertes

Les huit alertes du dossier de conception sont dans
[`files/rules/alerts.yaml`](../helm/platform/charts/monitoring-config/files/rules/alerts.yaml). Elles
portent l'étiquette `notify=email`, seule routée vers l'e-mail : les règles générales de
kube-prometheus-stack restent visibles dans Alertmanager et Grafana sans envoyer de
message. Une alerte critique fait taire les avertissements du même composant.

| Alerte | Condition | Gravité | Réf. | Fiche |
| --- | --- | --- | --- | --- |
| `ApplicationUnreachable` | Les sondes de la dernière minute ont toutes échoué | Critique | SLO1, SLO3 | [fiche](fiches/application-injoignable.md) |
| `ApiLatencyHigh` | 95e centile > 500 ms pendant 5 minutes | Avertissement | SLO2 | |
| `ApiErrorRateHigh` | Erreurs 5xx > 2 % pendant 5 minutes | Critique | BF8 | [fiche](fiches/erreurs-api.md) |
| `NodeDown` | node exporter muet pendant 2 minutes | Critique | HA2 | [fiche](fiches/noeud-indisponible.md) |
| `DatabaseReplicationLag` | Retard d'une réplique > 30 secondes pendant 2 minutes | Avertissement | HA7 | |
| `DatabaseBackupMissing` | Dernière sauvegarde réussie > 24 heures, ou aucune, pendant 30 minutes | Critique | HA8, SLO4 | [fiche](fiches/sauvegarde-manquante.md) |
| `DiskSpaceHigh` | Disque d'un nœud ou volume persistant rempli à plus de 80 % pendant 5 minutes | Avertissement | VOL3 | |
| `TlsCertificateExpiringSoon` | Certificat de l'application expirant dans moins de 14 jours | Avertissement | SEC3 | |

### Envoi par e-mail (BF9)

```
Prometheus ×2 ──▶ Alertmanager ×3 (grappe, déduplication) ──SMTP 587, STARTTLS──▶ Amazon SES ──▶ boîte de l'exploitant
```

- **Expéditeur** : `alerts@vae-ambre-bertucci.eu`, domaine vérifié dans SES (DKIM, phase 0).
- **Identifiants** : Alertmanager ne parle que SMTP, ce qui impose à SES un utilisateur IAM
  et sa clé d'accès, convertie en mot de passe SMTP. C'est la seule clé durable du projet.
  Elle est créée dans le socle (`terraform/bootstrap/ses.tf`) et ne peut envoyer que depuis
  l'adresse des alertes vers le destinataire des alertes. `make vault-init` la recopie
  dans le coffre de chaque environnement. Rotation :
  `terraform -chdir=terraform/bootstrap apply -replace=aws_iam_access_key.alert_smtp`, puis
  `make vault-init ENV=<env>` et `make platform ENV=<env> HELMFILE_ARGS="--selector name=kube-prometheus-stack"`.
- **Délais** : alertes critiques groupées 10 secondes puis envoyées, répétées toutes les
  heures tant qu'elles durent ; avertissements groupés 30 secondes, répétés toutes les
  4 heures ; un message « RÉSOLU » à la fin.
- **Objet** : `[preprod] ALERTE ApplicationUnreachable (critical)`, avec le lien vers la
  fiche de procédure dans le corps.

Budget de détection d'une panne complète (SLO3, moins de 2 minutes) : sonde toutes les
30 secondes, deux échecs consécutifs sur une minute, règle évaluée toutes les 15 secondes,
attente de 10 secondes dans Alertmanager, puis SES. Le test unitaire vérifie que l'alerte
se déclenche moins de 75 secondes après la dernière sonde réussie, et qu'un échec isolé ne
la déclenche pas ; `make alert-test` mesure la chaîne complète jusqu'à la boîte de
réception.

## Trafic simulé

Sans utilisateurs, les tableaux « Application » et « Base de données » restent plats et
l'archive WAL n'avance que par les écritures internes. `make traffic` envoie un trafic
d'utilisateurs fictifs sur l'adresse publique de l'API (sans tunnel), à faible débit :

| Part | Requête | Réponse attendue |
| --- | --- | --- |
| ≈ 80 % (lectures) | Suivi public d'un colis : jeu de test `LGT000000001` à `LGT000000500` s'il existe, et colis créés par le script | 200 |
| ≈ 3 % des lectures | Numéro de suivi inconnu (faute de frappe) | 404 |
| ≈ 2 % des lectures | Liste d'administration, avec le jeton d'administration | 200 |
| ≈ 20 % (écritures) | Création d'un colis, puis positions qui suivent son cycle de vie (`created` → `in_transit` → `out_for_delivery` → `delivered`, quelques `returned`) | 201 |

```sh
make traffic ENV=local                         # application de make app-local-up, gratuit
make traffic ENV=preprod                       # 2 requêtes/s pendant 10 minutes
make traffic ENV=preprod RATE=5 DURATION=1h WRITE_RATIO=0.3
make traffic ENV=preprod DURATION=0            # jusqu'à Ctrl+C
make traffic ENV=preprod TRAFFIC_ARGS="--workers 4 --random-seed 1"   # options : scripts/traffic.py --help
make traffic ENV=prod CONFIRM=yes              # les colis fictifs restent dans la base
```

- Les jetons sont lus dans le coffre Ansible et passés au script par son environnement :
  ils n'apparaissent ni dans la ligne de commande, ni dans le journal (`.logs/traffic-*.log`).
- Les arrivées sont aléatoires (loi de Poisson) autour du débit visé ; huit requêtes au plus
  sont en vol, sur des connexions conservées. Si toutes sont occupées, la requête est
  sautée et comptée, plutôt que mise en file : le script ne fait jamais monter la charge
  par lui-même. Au-delà de 20 requêtes/s, `--force` est exigé (petits nœuds).
- Arrêt propre en fin de durée, sur Ctrl+C ou SIGTERM : les requêtes en cours se terminent,
  puis un bilan par opération (nombre, échecs, médiane, 95e et 99e centiles, codes HTTP)
  et le 95e centile comparé aux 500 ms de SLO2. Arrêt de sécurité si plus de la moitié des
  50 dernières requêtes échouent, et au premier refus de jeton (401).
- Le certificat Let's Encrypt de test de la préproduction est accepté avec un
  avertissement (`--tls verify` pour le refuser).
- Les colis créés ont pour destinataire `Simulation <date-heure> #n` : ils sont
  reconnaissables dans la page d'administration. Aucune route ne supprime de colis ; en
  préproduction ils disparaissent avec l'environnement à `make down`, sauf si la base est
  recréée depuis sa sauvegarde (`database.recovery`).

Le temps mesuré par le script comprend le réseau et le répartiteur ; celui du tableau
« Application » est mesuré dans l'API. Le lancer pendant `make alert-test` ou
`make db-restore-test` donne des preuves sous charge (requêtes en échec pendant la panne,
dernières écritures retrouvées après restauration).

## Mise en route et preuves

```sh
make login
terraform -chdir=terraform/bootstrap apply   # une fois : utilisateur SMTP des alertes, Cognito
make vault-init ENV=preprod                  # recopie les réglages SMTP et Cognito, crée les mots de passe
make up ENV=preprod && make config ENV=preprod
make tunnel ENV=preprod                      # terminal 2
make platform ENV=preprod                    # composants du cluster, supervision comprise
make app-deploy ENV=preprod                  # PodMonitor de PostgreSQL, route /api/healthz
make monitoring-check ENV=preprod            # preuve : 
make monitoring-access ENV=preprod           # adresses publiques ; captures des 6 tableaux
make alert-test ENV=preprod                  # preuve : panne, alerte, e-mail chronométrés
```

| Élément | Preuve |
| --- | --- |
| Haute disponibilité | `make monitoring-check` : pods, nœuds et zones |
| Mesures collectées | Même sortie : cibles par job, sonde ; capture de la page Targets de Prometheus |
| Indicateurs de service | Fichier de règles, sortie de `make lint-monitoring`, tableau des SLO ci-dessus, valeurs de `make monitoring-check` |
| Tableaux de bord | Captures des 6 tableaux de bord |
| Alertes | Fiches de procédure (`docs/fiches/`), e-mail d'alerte |
| Chaîne d'alerte de bout en bout | Journal de `make alert-test` et e-mail horodaté (en-têtes) |

Avant de publier un journal ou une capture dans le dépôt, vérifier qu'il ne montre ni
l'adresse e-mail du destinataire, ni l'identifiant du compte AWS, ni d'adresse IP publique :
le dépôt est public.

## Écarts au dossier de conception

- **Taille** : Prometheus garde 2 jours (2 Go au plus) sur un volume temporaire du nœud
  (`emptyDir`) au lieu d'un volume EBS : environnement détruit à chaque session, aucun coût
  ni instantané, et pas de réplique bloquée dans une zone perdue. L'autre réplique garde
  l'historique si une réplique redémarre. Ressources réduites pour tenir sur les nœuds de
  travail t3.medium des deux environnements (`worker_instance_type`), au lieu des t3.large
  du dossier de conception.
- **Composants internes du plan de contrôle** : ordonnanceur, gestionnaire de contrôleurs,
  etcd et kube-proxy non collectés (mesures sur `127.0.0.1` seulement). Les ouvrir
  demanderait de changer la configuration kubeadm et les groupes de sécurité.
- **Bastion** : non supervisé. Il ne porte aucun service ; une panne n'empêche que
  l'administration et les pipelines.
- **Clé SMTP durable** : seule exception à « aucune clé permanente », imposée par SMTP, et
  limitée à un expéditeur et un destinataire.
- **Sonde interne au cluster** : le blackbox exporter tourne dans le cluster mais passe par
  la NAT et le répartiteur public. Une panne totale du cluster coupe aussi la sonde ; une
  sonde vraiment externe (service tiers) compléterait le dispositif en production.
- **Interfaces publiées sur Internet** : le dossier les gardait internes, et OBJ4 exclut
  tout accès d'administration direct depuis Internet. Elles sont publiées pour être
  consultées sans tunnel, derrière Amazon Cognito (mot de passe et TOTP, sessions de
  12 heures au plus) ; l'administration des serveurs et du cluster reste réservée au
  bastion. Seul Alertmanager permet une action (poser un silence), réservée au groupe
  `admins`. Le contrôleur F5 NGINX libre ne sait pas déléguer
  l'authentification (`auth_request` demande les snippets, désactivés) : oauth2-proxy se
  place donc en proxy devant Prometheus et Alertmanager, un par interface.
