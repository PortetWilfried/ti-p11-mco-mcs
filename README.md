# Projet 11 — Assurer le MCO et le MCS d'un parc informatique et optimiser son fonctionnement

> Projet réalisé dans le cadre de la formation **Technicien Informatique** (OpenClassrooms — RNCP niveau 5), mars 2026.

## Contexte

Industrialisation des opérations d'**administration récurrente** d'un parc Windows pour la société fictive **Open Soleil** :

- **MCO** (Maintien en Condition Opérationnelle) — les postes doivent rester fonctionnels au quotidien
- **MCS** (Maintien en Condition de Sécurité) — les postes doivent rester à jour et conformes

Objectif : **zéro intervention manuelle** sur la mise en service d'un poste neuf, sur l'installation des applications, sur les mises à jour Windows/applicatives, et sur les sauvegardes utilisateurs.

## 4 piliers couverts

| # | Pilier | Outils retenus |
|---|---|---|
| 1 | **Mise en service standardisée** d'un poste | OOBE + naming `PCF-DEL-XX` + jonction `open-soleil.loc` + déplacement OU |
| 2 | **Installation centralisée** des applications | **GPO** + **tâche planifiée** + **PowerShell** + **Chocolatey** |
| 3 | **Sauvegardes** centralisées des données utilisateurs | **UrBackup Server** (full + incrémentielle, rétention différenciée) |
| 4 | **Mises à jour automatisées** Windows + applicatives | **GPO** + **PowerShell** + **PSWindowsUpdate** + **Chocolatey** + log centralisé |
| 5 | **Sauvegarde + chiffrement** de la base GLPI | Bash + **OpenSSL** + **signature HMAC** + crontab |
| 6 | **Supervision active** + **rapport d'analyse d'alerte** | **Nagios Core** + investigation PowerShell + plan d'action |

## Architecture cible

```
                  ┌─────────────────────────────────┐
                  │      open-soleil.loc            │
                  │      (Forêt AD + DNS + DHCP)    │
                  └────────────────┬────────────────┘
                                   │
        ┌──────────────────────────┼──────────────────────────┐
        │                          │                          │
┌───────┴────────┐       ┌─────────┴─────────┐       ┌────────┴────────┐
│ SRV-MAIN-01    │       │ srv-glpi-01       │       │ Postes clients  │
│ (DC Win 2022)  │       │ (Debian + MariaDB)│       │ PCF-DEL-11,…    │
├────────────────┤       ├───────────────────┤       │ (Win 11)        │
│ • AD DS        │       │ • GLPI (inventaire│       ├─────────────────┤
│ • DHCP/DNS     │       │   centralisé)     │       │ • GLPI Agent    │
│ • UrBackup     │       │ • Sauvegarde SQL  │       │ • UrBackup Cli. │
│   Server :55414│       │   chiffrée AES    │       │ • 2 tâches      │
│ • E:\PartageGPO│       │   + HMAC          │       │   planifiées via│
│ • S:\logs\…    │       │ • Cron samedi 04h │       │   GPO           │
│   (log central │       │   → copie vers    │       └─────────────────┘
│   des MAJ)     │       │   SRV-MAIN-01     │
└────────────────┘       └───────────────────┘
                                   │
                  ┌────────────────┴────────────────┐
                  │      Nagios Core                │
                  │      29 services supervisés     │
                  │      (3 hôtes + internet)       │
                  └─────────────────────────────────┘
```

## Pilier 1 — 🚀 Mise en service standardisée d'un poste

Procédure documentée pour qu'**un nouveau poste soit prêt en moins d'une heure**, peu importe le technicien qui s'en charge :

1. Déploiement OS / configuration OOBE si poste neuf
2. **Compte local `admsoleil`** créé avec mot de passe robuste pendant l'OOBE
3. Vérification IP DHCP (pool `10.101` → `10.200`) + accès WAN (`ping google.com`)
4. **Renommage** selon la convention : `PCF-DEL-11` (Poste Client Fixe – Dell – 11)
5. **Jonction au domaine** `open-soleil.loc`
6. Déplacement dans l'OU **`Ressources > Clients`** → applique les GPO ciblées (voir piliers 2 et 4)

📄 [Fiche technique de mise en service (14 pages)](docs/02-fiche-technique-mise-en-service.pdf)

## Pilier 2 — 📦 Installation centralisée des applications via Chocolatey

**Le problème** : installer manuellement Chrome, KeePass, GLPI Agent, UrBackup sur chaque nouveau poste = perte de temps + risques d'oubli.

**La solution** : une GPO déploie une tâche planifiée qui lance un script PowerShell **au démarrage du poste**, qui installe Chocolatey et toutes les apps métier.

### La GPO `C-Task_Script_InstallChocoApps`

| Paramètre | Valeur |
|---|---|
| Liée à | OU `Ressources > Clients` (postes uniquement) |
| Compte d'exécution | **NT AUTHORITY\SYSTEM** |
| Déclencheur | **À chaque démarrage du poste** |
| Script | `Install-ChocoApps.ps1` (stocké sur `E:\PartageGPO`) |

### Applications installées automatiquement

| Application | Rôle |
|---|---|
| Google Chrome | Navigateur web |
| Joplin | Prise de notes et organisation |
| KeePass XC | Gestionnaire de mots de passe |
| **GLPI Agent** | Remontée automatique d'inventaire vers GLPI |
| **UrBackup Client** | Sauvegarde automatique des données utilisateur (pilier 3) |

### Logique du script

1. Vérifier la présence de Chocolatey, l'installer si absent (après contrôle accès WAN)
2. Pour chaque app de la liste, vérifier si elle existe sur le dépôt Chocolatey, l'installer si absente
3. Nettoyer les logs (garder les 60 dernières lignes)
4. Tracer chaque action dans `C:\ProgramData\Logs-Scripts\PCF-DEL-XX-choco-install.log` + copie vers `\\SRV-MAIN-01\S:\logs\clients_installchocoapps`

## Pilier 3 — 💾 Sauvegardes centralisées avec UrBackup Server

### Pourquoi UrBackup ?

| Critère | UrBackup |
|---|---|
| Coût | **Gratuit** (open source) |
| Interface | Web (port `:55414`) |
| Multi-OS | Win + Linux + macOS |
| Sauvegarde live | ✓ |
| Compression + déduplication | ✓ |

### Politique appliquée

| Paramètre | Valeur |
|---|---|
| Serveur | `srv-main-01:55414` |
| Répertoire sauvegardé | `C:\Users` |
| Exclusions | `Default`, `Default User`, `Public`, `All Users` |
| Sauvegarde **complète** | **Lundi 13h–14h** (hebdomadaire) |
| Sauvegarde **incrémentielle** | **Lundi–vendredi 16h–17h** (quotidienne) |
| **Rétention** | **14 incrémentielles + 2 complètes** |

### Procédure de vérification

- Connexion à l'interface web UrBackup avec le compte `userbackup`
- Menu **États** → vérification de la dernière sauvegarde (statut "OK")
- Menu **Journaux** → filtre "Tous" → vérifier l'état `Succeeded`
- **Test de restauration** : suppression d'un fichier test sur le bureau, restauration via l'interface, vérification du `Successfully` dans les journaux

> Une sauvegarde non testée n'est **pas** une sauvegarde. Tests réussis sur `PCF-DEL-11` documentés.

## Pilier 4 — 🔄 Mises à jour Windows + applicatives entièrement automatisées

### La GPO `C-Task_Script_UpdateWindowsAndChoco`

| Paramètre | Valeur |
|---|---|
| Liée à | OU `Ressources > Clients` |
| Compte | **NT AUTHORITY\SYSTEM** |
| Déclencheur | **Lundi → vendredi à 12h00** (hebdomadaire) |
| Programme | `powershell.exe` |
| Arguments | `-NonInteractive -NoProfile -ExecutionPolicy Bypass -File "\\srv-main-01\PartageGPO\Update-WindowsAndChoco.ps1"` |
| Exécution sans session ouverte | ✅ Activée |
| Privilèges élevés | ✅ Activés |

### Le script — vue d'ensemble

📄 [Update-WindowsAndChoco.ps1 (complet)](scripts/Update-WindowsAndChoco.ps1)

**5 étapes** :

```
1. Initialisation du journal
   └─ C:\ProgramData\Logs-Scripts\<HOSTNAME>-updates.log
   └─ Rotation : 60 dernières lignes conservées
   └─ Header horodaté à chaque exécution

2. Vérification et installation du module PSWindowsUpdate
   ├─ NuGet provider
   ├─ PSGallery marquée Trusted
   └─ Install-Module PSWindowsUpdate -Scope AllUsers

3. Mises à jour Windows
   ├─ Get-WindowsUpdate -MicrosoftUpdate
   └─ Install-WindowsUpdate -AcceptAll -IgnoreReboot

4. Mises à jour Chocolatey
   ├─ choco outdated --limit-output
   └─ choco upgrade all -y --no-progress

5. Copie du log vers \\SRV-MAIN-01\logs\clients_updates
```

### Vérifications post-déploiement

```powershell
# Côté poste client (PCF-DEL-11)
gpresult /r /scope:computer            # GPO bien appliquée ?
Get-WUHistory -Last 10                 # Historique des 10 dernières MAJ Windows
choco list                              # Apps installées
choco outdated                          # 0 résultat = tout à jour
Get-Content C:\ProgramData\Logs-Scripts\PCF-DEL-11-updates.log
```

### Avantages

- **Aucune intervention utilisateur** : la tâche tourne sans session ouverte
- **Visibilité centralisée** : tous les logs sont consolidés sur `\\SRV-MAIN-01\logs\clients_updates`
- **Robustesse** : chaque étape est dans un try/catch indépendant — l'échec d'un composant n'arrête pas les autres
- **Aucun redémarrage forcé** : `-IgnoreReboot` permet de planifier les reboots séparément

## Pilier 5 — 🔐 Sauvegarde + chiffrement de la base GLPI

La base GLPI est **le SI dans le SI** : elle contient l'inventaire de tout le parc. La perdre, c'est perdre la connaissance opérationnelle.

### Script `backup_sql.sh` sur `srv-glpi-01`

| Étape | Action |
|---|---|
| 1 | **Dump SQL** de la base `glpidb` avec `mysqldump` |
| 2 | **Compression** avec `tar.gz` |
| 3 | **Chiffrement** AES via OpenSSL (clé stockée en coffre-fort) |
| 4 | **Signature HMAC** de l'archive chiffrée → permet de détecter une corruption ou un changement non autorisé |
| 5 | **Nettoyage local** : suppression des archives chiffrées de plus de 30 jours |
| 6 | **Copie** vers le partage Windows `\\SRV-MAIN-01\E:\Dumps` |
| 7 | **Nettoyage distant** : suppression des anciennes archives chiffrées sur le serveur distant |
| 8 | **Copie du log** vers le partage Windows |

### Planification (crontab)

```cron
0 4 * * 6 /home/admsoleil/dumps/backup_sql.sh
```

→ **Tous les samedis à 4h00**, hors heures bureau.

### Format des artefacts produits

```
glpidb_2026-03-03_16-00.sql.tar.gz.enc      ← archive chiffrée
glpidb_2026-03-03_16-00.sql.tar.gz.enc.sig  ← signature HMAC
```

> Le fait de **chiffrer ET signer** est une bonne pratique : le chiffrement empêche la lecture, la signature détecte une altération. Les deux sont nécessaires.

## Pilier 6 — 📊 Supervision avec Nagios + rapport d'analyse d'alerte

### Infrastructure supervisée

**29 services** sur **3 hôtes** + `internet` :

| Hôte | Services principaux |
|---|---|
| `internet` | Ping WAN |
| `localhost` (Nagios) | Système (CPU, RAM, disque, ping, HTTP, SSH, **update paquets**) |
| `srv-glpi-01` | CPU, RAM, ping, HTTP (apache2), SSH, **Service base de données (mariadb)** |
| `srv-main-01` | AD, DHCP, DNS, RDP, NTDS, **Update Windows**, espaces lecteurs **C/E/S** |

### 🚨 Cas réel — Alerte CRITICAL sur srv-main-01 (Espace lecteur E)

**Alerte reçue** :

```
CRITICAL : srv-main-01 — Espace lecteur E — Used_percent was 87.70 %
(4,38 Go / 5 Go — 0,61 Go libres)
```

Le lecteur E héberge **3 actifs critiques** :
- `E:\Dumps` (sauvegardes chiffrées GLPI hebdomadaires)
- `E:\PartageGPO` (scripts PowerShell déployés par GPO sur tout le parc)
- Divers dossiers de données

### Investigation (sans modification du système)

Analyse de l'occupation via PowerShell. **3 causes racines identifiées** :

| # | Cause | Taille |
|---|---|---|
| 1 | Dossier `backups anciens employés - à archiver` jamais traité | **2 Go** |
| 2 | Dossier `à trier` (fichiers non classifiés accumulés) | **1,24 Go** |
| 3 | `database_crm_manuel.sql` (dump CRM **en clair**, daté 25/08/2025) | **500 Mo** |

Plus des fichiers d'installation obsolètes : ISO pfSense (417 Mo), setup UrBackup (32 Mo), `ncpa-latest.exe` (23 Mo).

### Impact / risques classés

| Risque | Niveau | Justification |
|---|---|---|
| **Sauvegardes GLPI en danger** | 🔴 Élevé | Avec < 700 Mo libres, le cycle samedi 4h va échouer → en cas de crash de `srv-glpi-01`, **aucune restauration possible** |
| **Données CRM en clair sur partage** | 🟠 Sécurité | Non-conformité à la politique de sauvegarde (chiffrement obligatoire). Si fuite : exposition de données sensibles client |
| **Services GPO menacés** | 🟡 Moyen | Si E:\ se remplit, `E:\PartageGPO` devient inaccessible en écriture → impacte les déploiements clients |
| Impact opérationnel immédiat | ✅ Aucun | AD, DHCP, DNS, RDP restent fonctionnels |

→ Niveau global : **ÉLEVÉ — action requise sous 24 à 48 h**

### Actions correctives (court terme)

1. **Archiver ou supprimer** le dossier `backups anciens employés - à archiver` (2 Go) — déplacement vers NAS d'archivage après validation. **Libère 2 Go immédiatement** → ramène l'occupation à ~47 %.
2. **Supprimer `database_crm_manuel.sql`** (500 Mo). Si conservation nécessaire → **chiffrer avec OpenSSL** selon la procédure standard puis déplacer hors du lecteur E. Supprimer aussi les ISO pfSense et exécutables obsolètes.

### Actions préventives (long terme)

1. **Ajouter une politique de rétention 30 jours** dans `backup_sql.sh` → suppression auto des dumps de plus de 30 jours. **Empêche l'accumulation progressive**.
2. **Ajouter un seuil WARNING à 70 %** dans Nagios (actuellement seul le seuil CRITICAL à 85 % est actif). Permet d'**anticiper** plusieurs jours à l'avance, sans urgence.

📄 [Rapport d'analyse d'alerte complet](docs/04-rapport-analyse-alerte.pdf)

## Inventaire centralisé dans GLPI

Le passage à **GLPI** (au lieu d'OCS seul du projet 10) permet d'avoir :
- L'**inventaire CMDB** (postes, écrans, périphériques, contrats, licences)
- Le **ticketing ITIL** (helpdesk niveau N1/N2/N3)
- La **base de connaissance** intégrée
- L'intégration native avec **OCS Inventory** via le plugin

📄 [Inventaire GLPI — état du parc Open Soleil](docs/01-inventaire-glpi.pdf)

## Démarche complète

1. **Conception** des conventions de nommage et des OU AD ciblées par GPO
2. **Création des 2 scripts PowerShell** (`Install-ChocoApps.ps1` et `Update-WindowsAndChoco.ps1`)
3. **Création des 2 GPO** liées à l'OU `Clients` avec exécution en `SYSTEM`
4. **Déploiement et tests** sur la VM `PCF-DEL-11`
5. **Installation et configuration UrBackup Server** + déploiement du client
6. **Écriture du script bash** `backup_sql.sh` avec chiffrement OpenSSL + HMAC
7. **Planification cron** + premier dump validé
8. **Configuration Nagios** pour superviser les nouveaux indicateurs (espace disque, update Windows, services)
9. **Traitement d'une alerte réelle** avec rapport d'analyse complet (cause racine → impact → actions correctives et préventives)
10. **Rédaction de la fiche technique de mise en service** (14 pages) à destination des futurs techniciens

## Difficultés rencontrées et solutions

### Problème 1 — Le module PSWindowsUpdate refusait de s'installer en SYSTEM

- **Symptôme** : `Install-Module : Le terme 'Install-Module' n'est pas reconnu` quand exécuté par la tâche planifiée.
- **Cause** : sur les postes Windows 11 sans mise à jour initiale, PowerShellGet et NuGet ne sont pas pré-installés. En contexte utilisateur ils s'installent à la volée, mais pas en `SYSTEM`.
- **Solution** : ajout dans le script de `Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -ForceBootstrap` + `Set-PSRepository -Name PSGallery -InstallationPolicy Trusted` **avant** l'`Install-Module`.
- **Leçon** : ce qui marche en interactif user **ne marche pas forcément en SYSTEM**. Toujours tester dans le contexte d'exécution réel.

### Problème 2 — La tâche planifiée tournait mais le log distant n'apparaissait jamais

- **Symptôme** : le log local `C:\ProgramData\Logs-Scripts\PCF-DEL-11-updates.log` était bien mis à jour, mais aucune trace dans `\\SRV-MAIN-01\logs\clients_updates`.
- **Cause** : le compte `SYSTEM` du poste client n'a **aucun droit** sur le partage SMB du DC.
- **Solution** : sur le partage `\\SRV-MAIN-01\logs`, ajout du groupe `Ordinateurs du domaine` avec permission **Modifier**. Le compte `SYSTEM` d'un poste s'authentifie au partage en tant qu'`OPEN-SOLEIL\PCF-DEL-11$` (compte machine), qui est membre de ce groupe.
- **Leçon** : pour qu'un script `SYSTEM` écrive sur un partage réseau, c'est le **compte machine** (`HOSTNAME$`) qui s'authentifie. Lui donner les bons droits sur le partage.

### Problème 3 — La sauvegarde GLPI chiffrée n'était pas vérifiable avant restauration

- **Symptôme** : aucune façon de savoir si l'archive `.enc` était corrompue **avant** d'essayer de la déchiffrer le jour J.
- **Solution** : ajout d'une signature **HMAC-SHA256** (`.sig`) générée juste après le chiffrement. En cas de doute → on vérifie la signature → ça atteste de l'intégrité **sans avoir à déchiffrer**.
- **Leçon** : dans une chaîne de sauvegarde, **chiffrement et intégrité sont 2 choses distinctes**. Ne pas confondre confidentialité (AES) et authenticité/intégrité (HMAC).

## Compétences validées

- Définir et appliquer une **convention de nommage** de parc
- **Industrialiser** la mise en service d'un poste (procédure reproductible)
- Concevoir et déployer des **GPO** orchestrant des **tâches planifiées + scripts PowerShell**
- Mettre en œuvre **Chocolatey** pour la gestion centralisée des applications
- Mettre en place **UrBackup Server** pour les sauvegardes utilisateurs
- Mettre en place une **chaîne de sauvegarde sécurisée** (dump SQL + AES + HMAC + cron)
- **Superviser** un SI avec **Nagios Core** et **gérer une alerte critique de bout en bout**
- Rédiger un **rapport d'analyse d'alerte** avec actions **correctives** ET **préventives** différenciées
- Rédiger une **fiche technique de mise en service** exploitable par un futur technicien

## Livrables

### 📚 Documentation technique
- 📄 [Fiche technique de mise en service Windows (14 pages, V3.0)](docs/02-fiche-technique-mise-en-service.pdf) — procédure complète depuis l'OOBE jusqu'à la vérification post-GPO
- 📄 [Inventaire GLPI — état du parc Open Soleil](docs/01-inventaire-glpi.pdf)
- 📄 [Rapport GPMC des GPO déployées](docs/03-rapport-gpo-gpmc.htm)
- 📄 [Rapport d'analyse d'alerte CRITICAL (Espace lecteur E)](docs/04-rapport-analyse-alerte.pdf)

### 💻 Code
- 💻 [Update-WindowsAndChoco.ps1 — script de mise à jour Win + Chocolatey](scripts/Update-WindowsAndChoco.ps1)

## Liens

- [← Retour au portfolio](https://github.com/PortetWilfried)
- [Projet 7 — Premiers scripts PowerShell](https://github.com/PortetWilfried/ti-p07-powershell) — fondations
- [Projet 10 — Inventaire + sauvegarde + supervision](https://github.com/PortetWilfried/ti-p10-inventaire-sauvegarde-supervision) — étape précédente avec OCS
