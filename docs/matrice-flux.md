# Matrice des flux et groupes de sécurité

Exigences SEC1 et SEC2. Chaque flux de la matrice du [dossier de conception](../DESIGN.md) (§ 3.1) est
traduit en règles de groupes de sécurité dans
[`terraform/platform/modules/security/main.tf`](../terraform/platform/modules/security/main.tf).
Tout ce qui n'apparaît pas ici est refusé : les groupes sont créés vides (Terraform retire
la règle sortante « tout autoriser » qu'AWS ajoute par défaut) et le groupe par défaut du
VPC est vidé de ses règles. La description de chaque règle commence par le numéro du flux,
ce qui permet de la retrouver dans la console AWS.

| N° | Flux du dossier de conception | Port | Source → destination | Règles Terraform |
| --- | --- | --- | --- | --- |
| F1 | Internet vers le répartiteur | TCP 443 (et 80) | `0.0.0.0/0` → `public_lb` | `public-lb-https`, `public-lb-http` |
| F2 | Répartiteur vers les nœuds de travail | TCP 30443 et 30080 (NodePorts de l'Ingress) | `public_lb` → `worker` | `worker-ingress-https`, `worker-ingress-http` (entrée), `public-lb-https`, `public-lb-http` (sortie) |
| F3 | Poste d'administration vers le bastion | TCP 22 | `admin_cidrs` → `bastion` (préproduction : `0.0.0.0/0`, voir plus bas) | `bastion-ssh-admin-<adresse>`, ou `bastion-ssh-admin` |
| F4 | Bastion vers les nœuds | TCP 22 | `bastion` → `node` | `node-ssh-bastion`, `bastion-ssh-nodes` |
| F5 | Pipeline GitHub vers le bastion | TCP 22 | adresse du runner → `bastion` | Règle temporaire ajoutée puis retirée par chaque job (`scripts/ci/runner-access.sh`, [pipelines](pipelines.md)) |
| F6 | Bastion vers le répartiteur interne | TCP 6443 | `bastion` → `api_lb` → `control_plane` | `bastion-api-lb`, `api-lb-bastion`, `api-lb-control-plane`, `control-plane-api-lb` |
| F7 | API vers la base de données | TCP 5432 | pod API → pods PostgreSQL | NetworkPolicies `api-to-database` et `database` (`helm/platform/charts/cluster-base`) ; au niveau AWS, le trafic entre pods passe encapsulé dans Calico VXLAN (F9, UDP 4789) |
| F8 | Nœuds vers Internet | TCP 443, 80, 587 | `node`, `bastion` → `0.0.0.0/0` par la NAT | `node-https`, `node-http`, `node-smtp`, `bastion-https`, `bastion-http` |
| F9 | Entre nœuds du cluster | voir ci-dessous | `node` → `node` | `node-*`, `control-plane-*`, `api-lb-nodes`, `node-api-lb` |

## Précisions et écarts

- **F1, port 80** : conformément au dossier de conception, il ne sert qu'au défi HTTP-01
  de Let's Encrypt (cert-manager) et à la redirection vers HTTPS faite par NGINX Ingress.
  Aucun contenu n'y est servi.
- **F2** : le répartiteur public est un Network Load Balancer en TCP. TLS se termine dans
  NGINX Ingress, qui détient les certificats cert-manager ; aucun certificat ACM n'est
  nécessaire.
- **F3** : `make up` autorise automatiquement l'adresse publique du poste au moment de la
  création (`ADMIN_CIDR`). `0.0.0.0/0` est refusé par une validation de `admin_cidrs`.
  La variable `allow_bastion_access_from_any_ip` remplace toutefois ces règles par une
  seule, `bastion-ssh-admin`, ouverte à `0.0.0.0/0`. Elle vaut `true` en préproduction
  (`environments/preprod.tfvars`) et `false` en production : en préproduction, le bastion
  n'est donc protégé que par l'authentification par clé, fail2ban et le durcissement SSH
  (rôle Ansible `hardening`). C'est un écart à SEC2, propre à la VAE : cette option sert
  uniquement à accéder à l'infrastructure depuis la salle d'examen et n'existerait pas en
  situation réelle.
- **F5** : GitHub publie plusieurs milliers de plages d'adresses pour ses runners, bien
  au-delà des 60 règles d'un groupe de sécurité. Chaque job ajoute donc l'adresse de son
  runner (`/32`) au groupe du bastion au début et la retire à la fin, même en cas d'échec.
  Les rôles IAM `config` et `app` ne peuvent modifier que les règles d'entrée des groupes
  `*-bastion` du projet. La règle est créée hors de Terraform, qui gère chaque règle comme
  une ressource séparée et ne la supprime donc pas.
- **F8** : deux écarts au dossier de conception, qui ne prévoit que les images, les mises
  à jour et S3 par la NAT. Le port 587 est ajouté pour l'envoi des alertes par Amazon SES
  (SMTP avec STARTTLS). Le trafic vers S3 passe par un point de terminaison de passerelle
  gratuit, sans traverser la NAT.
- **F9** : ports ouverts entre nœuds uniquement, ceux du dossier de conception. En sortie,
  les nœuds peuvent tout envoyer aux autres nœuds (`node-intra-cluster`) : le filtrage se
  fait à l'entrée.

| Port | Usage | Groupe destination |
| --- | --- | --- |
| TCP 6443 | API Kubernetes (kubelet, service `kubernetes`) | `control_plane`, `api_lb` |
| TCP 2379-2380 | etcd, entre nœuds de gestion seulement | `control_plane` |
| TCP 10250 | API du kubelet (serveur d'API, collecte des mesures) | `node` |
| UDP 4789 | Réseau des pods Calico en mode VXLAN | `node` |
| TCP 5473 | Calico Typha | `node` |
| TCP 9100 | node exporter (Prometheus) | `node` |

Le filtrage fin entre composants applicatifs se fait ensuite par les NetworkPolicies
(`helm/platform/charts/cluster-base`). Comme seul UDP 4789 est ouvert pour le réseau des
pods, Calico est configuré en mode VXLAN, sans BGP ni IP-in-IP (rôle Ansible `cni`).
