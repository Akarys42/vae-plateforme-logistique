# Application de démonstration (phase 4)

Application de suivi de colis en trois tiers, générée pour le projet (le cahier des charges
exclut le développement fonctionnel) : elle sert à démontrer la conteneurisation, le
déploiement en haute disponibilité et la supervision.

| Dossier | Contenu |
| --- | --- |
| `api/` | API REST Node.js 26 (Fastify 5, `pg`, `prom-client`), migrations SQL, jeu de données de test, tests |
| `front/` | Page de suivi React 19 construite avec Vite, servie par NGINX non privilégié |
| `api/Dockerfile`, `front/Dockerfile` | Images multi-étapes, minimales, utilisateur non root |
| `compose.yaml`, `local/` | Environnement de test local complet, gratuit |

## API

| Méthode et chemin | Accès | Rôle |
| --- | --- | --- |
| `GET /api/parcels/{numéro}` | public | Statut, ville de destination et positions d'un colis. Le nom et l'adresse du destinataire ne sont jamais renvoyés (RGPD, CT1) |
| `POST /api/parcels` | jeton | Crée un colis et renvoie son numéro de suivi (`LG` + 10 caractères) |
| `POST /api/parcels/{numéro}/events` | jeton | Enregistre une position (lieu, latitude, longitude) et met à jour le statut |
| `GET /api/admin/parcels` | jeton admin | Liste de tous les colis avec les données personnelles, recherche (numéro, destinataire, ville), filtre par statut, pagination |
| `GET /api/admin/parcels/{numéro}` | jeton admin | Détail complet d'un colis et ses positions |
| `GET /api/docs/` | public | Documentation Swagger (OpenAPI 3.1) générée depuis les schémas de validation des routes ; `GET /api/docs/json` pour la description brute |
| `GET /api/version` | public | Version déployée (commit Git), utile pour montrer une livraison |
| `GET /api/healthz` | public | Sonde externe de la supervision (phase 7) : `200` si la base répond, sinon `503`. Reste à `200` pendant l'arrêt d'une réplique, qui sert encore ses dernières requêtes. Exclue des mesures de requêtes |
| `GET /healthz/live` | interne | Sonde de vivacité : le processus répond, sans dépendre de la base |
| `GET /healthz/ready` | interne | Sonde de disponibilité : le processus et la base répondent |
| `GET /metrics` | interne | Mesures Prometheus : histogramme `http_request_duration_seconds` par route et code, compteurs métier, état de la base |

Le jeton d'écriture (`Authorization: Bearer …`) représente les scanners des entrepôts et
les applications des chauffeurs. Le jeton d'administration est le seul qui lit les données
personnelles (moindre privilège, SEC4). L'Ingress ne publie que `/api/` : les sondes et
les mesures restent internes au cluster et absentes de la documentation.

## Front

| Page | Rôle |
| --- | --- |
| `/` | Suivi public : saisie d'un numéro, statut et positions du colis |
| `/admin` | Administration : tous les colis dans un tiroir à gauche (recherche, filtre par statut, chargement par pages de 50), suivi complet du colis sélectionné à droite. Le jeton d'administration est demandé à l'ouverture et gardé pour l'onglet seulement |

En local, le jeton d'administration est `local-only-admin-token` (voir `compose.yaml`).

Choix notables :

- **Arrêt propre** : à la réception de SIGTERM, l'API passe « non prête », continue de
  servir 5 secondes le temps que Kubernetes la retire du Service, puis termine les
  requêtes en cours. C'est ce qui permet une mise à jour sans erreur (HA9).
- **Base en TLS** : l'API vérifie le certificat de PostgreSQL avec l'autorité de
  CloudNativePG (SEC3).
- **Migrations** : `src/migrate.js` applique les fichiers de `migrations/` une seule fois,
  sous verrou, dans un Job lancé par Helm avant chaque mise à jour.
- **Données de test** : 500 colis fictifs (`LGT000000001` à `LGT000000500`), rechargés à
  chaque création de la préproduction. Le chargement est idempotent.

## Commandes

```sh
make app-test         # tests de l'API dans l'image de construction
make app-build        # images logistics-api et logistics-front, étiquetées par le commit
make app-scan         # Trivy : rapport dans .logs/, échec sur une vulnérabilité critique
make app-local-up     # application complète sur http://localhost:8000 (Docker Compose)
make app-local-down   # arrêt et suppression des données locales
```

L'environnement local applique les mêmes contraintes qu'en cluster : utilisateurs non
root, système de fichiers racine en lecture seule, aucune capacité Linux. Le conteneur
`gateway` y joue le rôle de l'Ingress.

Pour développer le front avec rechargement à chaud : `make app-local-up`, puis
`cd app/front && npm install && npm run dev` (Vite relaie `/api` vers le port 8000).
