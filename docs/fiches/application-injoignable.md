# Application injoignable (`ApplicationUnreachable`, critique)

**Signification** : les deux dernières sondes externes (une toutes les 30 secondes) ont
échoué. La sonde appelle `https://<hôte>/api/healthz` comme un utilisateur : DNS,
répartiteur public, contrôleur Ingress, une réplique de l'API, puis la base.

**Impact** : scanners, chauffeurs et clients ne peuvent plus enregistrer ni suivre les
colis (SLO1). Chaque minute consomme 2,3 % de la marge mensuelle de 43 minutes.

## Diagnostic

Suivre le chemin de la requête, de l'extérieur vers la base :

1. **Depuis le poste** : `curl -sv https://<hôte>/api/healthz`.
   - échec DNS ou délai dépassé : passer à l'étape 2 ;
   - `502` ou `503` du contrôleur : aucune réplique de l'API prête, étape 3 ;
   - `503 {"status":"database unreachable"}` : l'API répond, la base non, étape 4 ;
   - `200` : le service est revenu ; vérifier le code et la durée de la sonde dans Grafana
     (« Sonde externe : durée par étape ») pour identifier l'étape lente.
2. **Entrée** : `dig <hôte>` doit renvoyer le répartiteur public. Dans la console EC2,
   groupes cibles du répartiteur public : au moins une cible saine par zone. Sinon :
   `kubectl -n ingress get pods -o wide` (un contrôleur par nœud de travail).
3. **API** : `kubectl -n app get deploy,hpa,pods -l app.kubernetes.io/name=api -o wide`.
   - 0 réplique voulue : remettre `kubectl -n app scale deploy api --replicas=2` ;
   - pods en `CrashLoopBackOff` : `kubectl -n app logs deploy/api --previous` ;
   - pods `Pending` : manque de mémoire ou de nœud (tableau « Plateforme de conteneurs »).
4. **Base** : `make db-check ENV=<env>` ; `kubectl -n app get cluster logistics-db`.
   Une bascule automatique prend quelques secondes ; si aucune instance n'est primaire,
   suivre [la restauration](../restauration.md).

## Rétablissement

- Version défectueuse : `helm -n app rollback logistics` (la précédente révision), ou relancer
  le pipeline app sur le dernier commit sain.
- Zone ou nœud perdu : le service doit continuer sur les deux autres zones (HA2) ; si ce
  n'est pas le cas, voir [Nœud indisponible](noeud-indisponible.md).

## Vérification

L'alerte passe à « RÉSOLU » par e-mail dans les 5 minutes qui suivent le retour de la
sonde. `make monitoring-check ENV=<env>` doit tout afficher en `OK`.
