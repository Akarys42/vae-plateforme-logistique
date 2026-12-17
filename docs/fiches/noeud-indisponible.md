# Nœud indisponible (`NodeDown`, critique)

**Signification** : le node exporter d'un nœud Kubernetes ne répond plus depuis 2 minutes :
instance arrêtée, saturée ou coupée du réseau (HA2).

**Impact** : aucun en principe. Chaque composant a des exemplaires dans les autres zones :
API et front (2 au moins), base (2 instances restantes, dont le nouveau primaire si
nécessaire), contrôleurs Ingress, Prometheus et Alertmanager. Un deuxième nœud perdu dans
une autre zone mettrait la base en attente d'écriture (réplication synchrone).

## Diagnostic

1. Le nom du nœud est dans l'e-mail (`node`). `kubectl get nodes -o wide` : `NotReady` ?
2. Console EC2 (ou `aws ec2 describe-instance-status --instance-ids <id>`) : état de
   l'instance et contrôles de statut. Une instance arrêtée par erreur se relance par la
   console ; une instance en échec de contrôle système se redémarre.
3. Nœud joignable mais saturé : `make ssh ENV=<env>`, puis `free -m`, `df -h`,
   `journalctl -u kubelet --since -15min`.

## Rétablissement

- Instance redémarrée : le nœud repasse `Ready`, les pods reviennent seuls.
- Instance perdue : le plus sûr, dans cet environnement éphémère, est de recréer le serveur
  par le code : `make up ENV=<env>` (Terraform recrée l'instance manquante) puis
  `make config ENV=<env>` (jonction au cluster).
- Nœud de gestion perdu : etcd garde le quorum à 2 sur 3 ; le recréer de la même façon
  avant toute autre maintenance.

## Vérification

`kubectl get nodes` : 6 nœuds `Ready` ; `make app-check ENV=<env>` et
`make db-check ENV=<env>` : répartition sur les trois zones retrouvée.
