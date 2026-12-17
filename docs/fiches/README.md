# Fiches de procédure des alertes critiques

Exigence C10. Chaque alerte critique envoyée par e-mail renvoie à sa fiche par le lien
`runbook_url`. Une fiche dit ce que l'alerte signifie, son impact, comment confirmer le
diagnostic, comment rétablir le service et ce qu'il faut consigner ensuite.

| Alerte | Seuil | Fiche |
| --- | --- | --- |
| `ApplicationUnreachable` | Sonde externe en échec pendant 1 minute | [Application injoignable](application-injoignable.md) |
| `ApiErrorRateHigh` | Plus de 2 % de réponses 5xx pendant 5 minutes | [Erreurs de l'API](erreurs-api.md) |
| `NodeDown` | Serveur muet depuis 2 minutes | [Nœud indisponible](noeud-indisponible.md) |
| `DatabaseBackupMissing` | Aucune sauvegarde réussie depuis 24 heures | [Sauvegarde manquante](sauvegarde-manquante.md) |

Les quatre alertes d'avertissement (`ApiLatencyHigh`, `DatabaseReplicationLag`,
`DiskSpaceHigh`, `TlsCertificateExpiringSoon`) sont décrites dans
[la supervision](../supervision.md#alertes).

## Avant toute fiche

```sh
make login
make tunnel ENV=<env>                # terminal 1, reste ouvert
source scripts/use-env.sh <env>      # terminal 2 : KUBECONFIG de l'environnement
make monitoring-check ENV=<env>      # état des cibles, des SLO et des alertes en cours
make monitoring-access ENV=<env>     # adresses publiques (connexion Cognito), dossier « VAE » de Grafana
make grafana ENV=<env>               # secours sans Ingress ni Cognito : http://localhost:3000
```

Après l'incident : noter dans le journal de bord l'heure de l'alerte, la cause, l'action et
la durée d'indisponibilité (visible sur le tableau « Disponibilité et objectifs »).
