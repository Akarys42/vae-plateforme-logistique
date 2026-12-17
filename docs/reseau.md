# Schéma réseau

Exigences C2 et C4. Code : [`terraform/platform/modules/network`](../terraform/platform/modules/network).
Exemple de la préproduction (`10.10.0.0/16`) ; la production utilise `10.20.0.0/16`.

```mermaid
flowchart TB
  internet((Internet))
  admin([Poste d'administration])

  subgraph vpc["VPC 10.10.0.0/16 · eu-west-3"]
    igw[Passerelle Internet]
    s3ep[Point de terminaison S3<br/>passerelle, gratuit]

    subgraph za["Zone eu-west-3a"]
      puba["Public 10.10.0.0/24<br/>NAT · bastion · NLB public"]
      priva["Privé 10.10.16.0/20<br/>control-plane-a · worker-a · NLB API"]
    end
    subgraph zb["Zone eu-west-3b"]
      pubb["Public 10.10.1.0/24<br/>NLB public"]
      privb["Privé 10.10.32.0/20<br/>control-plane-b · worker-b · NLB API"]
    end
    subgraph zc["Zone eu-west-3c"]
      pubc["Public 10.10.2.0/24<br/>NLB public"]
      privc["Privé 10.10.48.0/20<br/>control-plane-c · worker-c · NLB API"]
    end
  end

  internet -- "443, 80" --> puba & pubb & pubc
  admin -- "SSH 22" --> puba
  puba & pubb & pubc --- igw
  priva & privb & privc -- "sortant 443, 80, 587" --> puba
  priva & privb & privc -.-> s3ep
```

| Élément | Préproduction | Production (par défaut) | Dossier de conception |
| --- | --- | --- | --- |
| Sous-réseaux publics | 3 × /24 | 3 × /24 | un par zone |
| Sous-réseaux privés | 3 × /20 | 3 × /20 | un par zone |
| Passerelles NAT | 1 | 1 (`nat_gateway_per_az = true` pour 3) | 1 en préproduction, 3 en production |
| Tables de routage privées | 3 (une par zone, prêtes pour une NAT par zone) | 3 | une par zone |

Avec une seule passerelle NAT, la perte de la zone a coupe l'accès sortant des deux autres
zones (images, mises à jour), mais pas le service : le trafic entrant passe par le
répartiteur, réparti sur les trois zones. Le passage à une NAT par zone ne change qu'une
variable ; c'est un écart assumé pour le coût (environ 0,05 USD par heure et par NAT).
