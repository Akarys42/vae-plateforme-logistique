# Erreurs de l'API (`ApiErrorRateHigh`, critique)

**Signification** : plus de 2 % des requêtes de l'API se terminent en erreur serveur (5xx)
depuis 5 minutes (BF8). Les erreurs 4xx (jeton absent, colis inconnu) ne comptent pas.

**Impact** : une partie des scans ou des positions n'est pas enregistrée ; les applications
des chauffeurs réessaient, mais la file s'allonge.

## Diagnostic

1. Grafana, tableau « Application », panneau « Requêtes par route et code » : quelle route,
   quel code, depuis quand. Comparer avec l'heure du dernier déploiement (pipeline app).
2. Journaux : `kubectl -n app logs deploy/api --since=15m | grep '"level":50'`
   (niveau error de pino).
3. Si les erreurs viennent de la base (`database unreachable`, délais) :
   `make db-check ENV=<env>`, connexions et retard sur le tableau « Base de données ».
   `max_connections` vaut 100 : au-delà, les nouvelles connexions sont refusées.
4. Si une seule réplique échoue : `kubectl -n app get pods -l app.kubernetes.io/name=api`
   et supprimer le pod en cause (le déploiement le recrée).

## Rétablissement

- Erreurs apparues avec une nouvelle version : `helm -n app rollback logistics`, puis
  corriger par une demande de fusion.
- Saturation (temps de réponse en hausse en même temps) : vérifier que l'autoscaler a de
  la marge (`kubectl -n app get hpa`, 6 exemplaires au plus) et la mémoire des nœuds.

## Vérification

Le taux d'erreurs repasse sous 2 % ; l'alerte se résout après 5 minutes sous le seuil.
