# HardenBox ISO avec simple-cdd

## Objectif

Ce repertoire construit une ISO d'installation HardenBox basee sur Debian 13.x avec `simple-cdd`.

La cible est la suite Debian `trixie`. Elle n'est pas verrouillee sur une version ponctuelle : chaque nouvelle construction utilise la version 13.x actuellement publiee sur les miroirs Debian, par exemple 13.6 puis 13.7.

L'ISO embarque les paquets construits depuis le repertoire `Packages` :

- `hb-common` ;
- `hb-common-config` ;
- `hb-sambaad` ;
- `hb-sambaad-promo` ;
- `samba-adws`, paquet de la derniere release de [Harden-Box-For-Samba-AD-ADWS](https://github.com/HardenSamba/Harden-Box-For-Samba-AD-ADWS), recupere a chaque construction et verifie avec l'empreinte SHA-256 publiee par GitHub. Il est conserve sur le media puis installe uniquement apres une promotion Samba AD reussie, qui enregistre le SPN `host/<fqdn>` et active le service.
- `secop-hardening`, durcissement ANSSI BP-028 construit par `Packages/HB-DurcissementHarden/build.sh` et installe dans tous les profils.

## Profils disponibles

L'installateur propose deux editions, en choix unique :

| Edition affichee | Profil simple-cdd | Contenu |
|---|---|---|
| Harden Box for Samba AD Core | `sambaad-core` | serveur durci sans interface graphique : assistant Common en console, puis assistant Web Samba AD accessible par tunnel SSH |
| Harden Box for Samba AD Desktop Experience | `sambaad-gui` | le meme serveur avec GNOME, OpenRSAT, PowerShell, HGPM et l'assistant SambaADPromo |

Les deux editions peuvent devenir controleur de domaine Samba AD, membre d'un domaine ou serveur autonome.

L'ecran de choix est defini par `installer/simple-cdd.templates`, que `build-iso.sh` substitue a celui genere par simple-cdd. `Choices-C` contient les noms des profils et `Choices` les libelles affiches ; la description existe en anglais et en francais selon la langue de l'installateur. La construction s'arrete si ces profils ne correspondent pas a la ligne `profiles` de `simple-cdd.conf`. Le profil `common` reste dans le depot mais n'est plus propose.

Samba AD ne necessite pas d'interface graphique. Le profil Core est plus leger, reduit la surface d'attaque et convient a l'administration distante. Le profil GUI est utile uniquement lorsque vous souhaitez lancer OpenRSAT directement sur le controleur de domaine.

## Bureau a distance (edition Desktop Experience)

La Connexion a distance de GNOME (RDP, port 3389) est activee automatiquement avec l'identifiant et le mot de passe du compte cree pendant l'installation :

1. `preseed/early_command` copie `installer/05hardenbox-rdp-credentials` dans `/usr/lib/finish-install.d` de l'installateur ;
2. ce crochet s'execute avant `06user-setup`, qui efface le mot de passe de debconf, et le depose avec l'identifiant dans `/var/lib/hardenbox/rdp-credentials` (root, 0600) lorsque GNOME Remote Desktop est installe ;
3. au premier demarrage, avant l'ecran de connexion, `hardenbox-rdp-setup.service` genere un certificat TLS auto-signe, configure le service systeme avec `grdctl --system rdp`, l'active, puis supprime le fichier d'identifiants ;
4. `deploy-debian13.sh` ouvre le port 3389 a toutes les sources dans `/etc/nftables.conf` pour le profil GNOME.

Le compte cree est aussi ajoute au groupe `remote-desktop`, dont les sessions distantes recoivent les autorisations polkit d'une session locale (`polkit-remote-as-local.py`). L'edition Core n'active pas le RDP.

## Tests du controleur de domaine (hb-sambaad-check)

Le paquet `hb-sambaad-check`, installe par les deux editions, verifie un controleur apres sa promotion. Sous GNOME, SambaADPromo ouvre automatiquement son interface `sambaad-check-gui` apres une promotion ou une correction reussie ; elle est aussi dans le menu (*Harden Box - Tests du controleur*). En edition Core, lancez :

```bash
sudo sambaad-check                     # rapport lisible
sudo sambaad-check --json              # rapport JSON
sudo sambaad-check --password-stdin    # ajoute les tests Kerberos et SMB (mot de passe Administrator)
```

| Categorie | Tests |
|---|---|
| Services | `samba-ad-dc`, `samba-adws`, `chrony` actifs |
| Configuration | role de controleur, royaume et NetBIOS, niveau fonctionnel |
| DNS du domaine | SOA, SRV LDAP, DC, Kerberos (TCP et UDP), kpasswd, catalogue global ; nom du DC resolu vers une adresse locale |
| Redirection DNS | redirecteurs presents et differents du DC, chacun joignable, resolution d'un nom externe (`debian.org` par defaut, `--external-name`) via Samba, serveurs DNS de `/etc/resolv.conf` |
| Ports | ports TCP 53, 88, 135, 389, 445, 464, 636, 3268, 3269, 9389 et UDP 53, 88, 123, 389, 464 a l'ecoute |
| Pare-feu | ces ports autorises par nftables lorsque la politique d'entree bloque |
| Heure | synchronisation Chrony, droits de `/var/lib/samba/ntp_signd` |
| Kerberos et partages | ticket pour Administrator, acces Kerberos a SYSVOL et NETLOGON (si le mot de passe est fourni) |
| Annuaire | reponse CLDAP, certificat LDAPS, `samba-tool dbcheck --cross-ncs`, `ntacl sysvolcheck`, roles FSMO |
| Replication | `samba-tool drs showrepl --summary` lorsque le domaine compte plusieurs DC |
| GPO | `samba-dcgpofix --check` : GPO par defaut conformes |

Codes de sortie : `0` tout est correct, `1` avertissements, `2` echecs. L'interface et le rapport suivent la langue du systeme (francais ou anglais).

## Durcissement secop-hardening

Les profils installent `secop-hardening` et `aide`. Le paquet n'est pas applique dans l'installateur : le `late_command` du preseed fixe `SECOP_ROLE` dans `/etc/secop/hardening.conf` (`samba-ad-dc` lorsque `hb-sambaad` est installe, `generic` pour le profil `common`), puis `secop-hardening-firstboot.service` lance `secop-harden apply` une seule fois au premier demarrage, avant l'ouverture des sessions. Le runner `hb-common` le reapplique ensuite a la fin de la configuration Common, qui regenere les images initramfs.

Les reglages par defaut du paquet s'appliquent : sysctl, modules noyau (stockage USB compris), permissions, sudo, umask, expiration des sessions, regles auditd et verification AIDE quotidienne. Le pare-feu `secop`, le durcissement SSH, les parametres GRUB et PAM restent desactives : nftables, SSH et GRUB sont deja geres par `hb-common` et `hb-sambaad`. N'activez pas `SECOP_FIREWALL` sur HardenBox : son jeu de regles commence par `flush ruleset` et remplacerait celui de `/etc/nftables.conf`.

Apres la configuration finale (promotion Samba AD comprise), construisez la base de reference AIDE :

```bash
sudo secop-harden aide-init
sudo secop-harden status
```

Tous les profils s'installent exclusivement depuis le DVD. A la fin de l'installation, les depots officiels Debian 13 (`trixie`, `trixie-updates` et `trixie-security`) sont configures dans `/etc/apt/sources.list.d/debian.sources`. OpenRSAT, PowerShell Core, les personnalisations GNOME et le depot Flatpak de SysD Manager sont telecharges et verifies pendant la construction de l'ISO, puis embarques sur le media.

Les comptes Debian sont preconfigures : `root` et le compte administrateur `hardenbox` (nom affiche *HardenBox*) ont tous deux le mot de passe `HardenBox!`. Le bureau a distance de l'edition Desktop Experience reprend ces identifiants. Les disques, parametres reseau et parametres Active Directory restent interactifs. Changez les mots de passe par defaut apres l'installation (`passwd` et `sudo passwd root`).

## Arborescence

```text
Distribution/
|-- build-iso.sh
|-- check-updates.sh      # verifie les versions des ressources epinglees
|-- simple-cdd.conf
|-- profiles/
|   |-- default.preseed
|   |-- common.description
|   |-- common.packages
|   |-- common.preseed
|   |-- sambaad-core.description
|   |-- sambaad-core.packages
|   |-- sambaad-core.preseed
|   |-- sambaad-gui.description
|   |-- sambaad-gui.packages
|   `-- sambaad-gui.preseed
|-- vendor-cache/         # ressources externes verifiees, generees
|-- local-packages/       # genere et ignore par Git
|-- images/              # travail simple-cdd, genere
`-- iso/                 # image finale et somme SHA256
```

## Prerequis

Construisez l'ISO sur Debian 13.x amd64 avec un acces Internet. Installez `simple-cdd` et ses dependances en tant qu'administrateur :

```bash
sudo apt update
sudo apt install simple-cdd flatpak ostree
```

Le paquet Debian installe notamment `debian-cd`, `reprepro`, `rsync`, `wget`, `dctrl-tools` et les modules Python requis. Le script utilise aussi `curl` pour les ressources externes et `xorriso` pour personnaliser les menus de demarrage de l'image :

```bash
sudo apt install curl xorriso
```

Prevoyez plusieurs gigaoctets d'espace libre pour le miroir partiel, les fichiers temporaires et l'ISO.

## Construire l'ISO

Depuis le repertoire `Distribution` :

```bash
./build-iso.sh
```

Le script effectue automatiquement les operations suivantes :

1. signale avec `check-updates.sh` les ressources externes epinglees dont une version plus recente est publiee, sans bloquer la construction ;
2. telecharge dans `vendor-cache` les ressources externes epinglees et verifie leurs sommes SHA256 ;
3. cree ou actualise un depot Flatpak local autonome contenant SysD Manager et ses runtimes, en excluant les extensions de langue partielles ;
4. reconstruit les paquets HardenBox avec `Packages/build-packages.sh`, dont `secop-hardening` via son propre `build.sh` ;
5. copie les paquets HardenBox, OpenRSAT et PowerShell dans `Distribution/local-packages` ;
6. retire du miroir de travail les anciennes occurrences de ces paquets locaux ;
7. met a jour le miroir Debian depuis `trixie`, `trixie-security` et `trixie-updates`, puis construit une ISO DVD amd64 avec `simple-cdd`, `--force-preseed` et Debian `trixie` ;
8. copie l'image finale et calcule sa somme SHA256.

Les paquets utilisent une valeur `SOURCE_DATE_EPOCH` stable issue du dernier commit. Une relance conserve ainsi les memes sommes pour une version inchangee.

`--force-preseed` est conserve pour la construction simple-cdd. La configuration Common est reportee apres le redemarrage pour les profils qui embarquent `hb-common-config` : assistant graphique sous GNOME ou assistant console en Core. La configuration Samba AD n'est jamais effectuee dans l'installateur.

Le depot local produit par simple-cdd n'est pas signe. Le preseed global autorise donc `base-installer` a utiliser ce media pendant `debootstrap`; les sommes des paquets et de l'ISO restent verifiees lors de la construction.

Debian 13 ne publie plus d'installateur i386. La configuration utilise donc `DI_WWW_HOME` pour recuperer directement l'installateur amd64 et `DISABLE_UEFI_32=1` pour neutraliser l'ancien ajout UEFI 32 bits de simple-cdd 0.6.9.

Fichiers produits :

```text
Distribution/iso/HardenBox-<tag>-amd64.iso
Distribution/iso/HardenBox-<tag>-amd64.iso.sha256
```

`<tag>` est le dernier tag Git de la branche construite (par exemple `V.0.3`), hors tags `iso-*` des pre-releases. Sans tag, l'ISO est nommee `HardenBox-dev-amd64.iso`.

La premiere construction telecharge les paquets Debian requis et peut etre longue. Les constructions suivantes reutilisent les donnees de travail de simple-cdd.

## Mises a jour des paquets et ressources

Chaque source de logiciels embarquee sur l'ISO suit sa propre politique de mise a jour :

| Source | Mise a jour | Controle |
|---|---|---|
| Paquets Debian | automatique a chaque construction | `simple-cdd` interroge `trixie`, `trixie-security` et `trixie-updates` |
| OpenRSAT, PowerShell, theme Windows-10, icones We10X, Add to Desktop | automatique a chaque construction, versions epinglees reecrites | `update-pinned-resources.py` (somme SHA-256 verifiee avec GitHub lorsqu'elle est publiee) |
| SysD Manager et runtimes Flatpak | automatique tous les 30 jours | horodatage `vendor-cache/flatpak.timestamp` |
| Module PowerShell HGPM | automatique a chaque construction, preversions comprises | empreinte publiee par la PowerShell Gallery |

### Paquets Debian

Aucune action n'est necessaire : chaque construction met a jour le miroir de travail avec la derniere version 13.x publiee et les correctifs de securite.

### Ressources externes epinglees

Les ressources GitHub sont epinglees dans `build-iso.sh` par URL et somme SHA256 : une construction donnee est reproductible et refuse une archive modifiee en amont.

Au debut de chaque construction, `build-iso.sh` lance `update-pinned-resources.py --apply`. Pour chaque ressource epinglee, l'outil recherche la derniere version stable (les preversions `preview`, `rc`, `beta`... sont ignorees ; une ressource epinglee sur un commit suit le dernier commit de la branche par defaut). Si elle est plus recente, il :

1. la telecharge dans `vendor-cache` et verifie sa somme SHA-256 avec l'empreinte publiee par GitHub lorsqu'elle existe (fichiers de release) ;
2. reecrit les sources : URL, nom du fichier et somme dans `build-iso.sh` (variable `POWERSHELL_DEB` comprise), version `+hardenbox` du reconditionnement d'OpenRSAT, `OPENRSAT_VERSION` et `OPENRSAT_SHA256` de `provision-samba-ad.sh`, noms et references des archives dans `deploy-debian13.sh` ;
3. relance la construction sur le `build-iso.sh` mis a jour.

Les fichiers modifies restent dans la copie de travail : verifiez-les puis commitez-les. Sans acces a GitHub, les versions epinglees sont conservees avec un avertissement.

```bash
./update-pinned-resources.py            # rapport seul (code 10 si une mise a jour existe)
./update-pinned-resources.py --apply    # applique les mises a jour sans construire
HARDENBOX_AUTO_UPDATE=0 ./build-iso.sh  # construction qui signale sans appliquer (check-updates.sh)
HARDENBOX_SKIP_UPDATE_CHECK=1 ./build-iso.sh   # aucune verification (hors ligne)
```

`check-updates.sh` reste disponible pour un rapport sous forme de tableau. L'API GitHub anonyme est limitee a 60 requetes par heure : en cas d'erreur repetee, fournissez un jeton avec `GITHUB_TOKEN=ghp_...`. Le workflow GitHub transmet le sien automatiquement.

### Module PowerShell HGPM

`build-iso.sh` embarque le module HGPM comme le ferait `Install-Module HGPM -AllowPrerelease` : `fetch-psgallery-module.py` retient la derniere version publiee sur la PowerShell Gallery, preversions comprises, verifie le paquet avec l'empreinte SHA-512 publiee par la Gallery et le conserve dans `vendor-cache/psgallery`. Le paquet `hb-sambaad` l'installe ensuite dans `/usr/local/share/powershell/Modules/HGPM/<version>`, l'emplacement *AllUsers* de PowerShell sous Linux, sur les profils `sambaad-core` et `sambaad-gui`.

Imposer une version :

```bash
HGPM_VERSION=0.1.4-alpha ./build-iso.sh
```

Sans acces a la Gallery, la plus haute version deja verifiee du cache est reutilisee avec un avertissement.

Le raccourci *Harden GPM* lance `Start-HGPM`, le lanceur des consoles du module. Les dependances Linux de HGPM sont installees par les deux editions : `msitools` (`msiextract`, modeles ADMX livres en MSI), `cabextract` (archives CAB) et `7zip` (archives CAB et modeles Office livres en `.exe` auto-extractible), `samba-common-bin` (`samba-tool`, `net`), `smbclient`, `krb5-user`, `libsasl2-modules-gssapi-mit` (Kerberos vers LDAP), `libldap2` (client OpenLDAP), `python3-samba` (journal d'audit, `samba-gpupdate`) et `bsdutils` (`logger`). L'edition Desktop Experience ajoute les bibliotheques de la fenetre Avalonia : `libfontconfig1`, `libx11-6`, `libice6` et `libsm6`.

La fenetre graphique de HGPM (Avalonia) telecharge normalement son runtime depuis nuget.org au premier lancement. Pour un fonctionnement hors ligne, `build-iso.sh` execute `Avalonia/Get-AvaloniaBinaries.ps1 -Rid linux-x64` du module avec le PowerShell deja en cache, extrait du paquet sans installation, et place le runtime (environ 18 Mo) dans `HGPM/<version>/Avalonia/bin/linux-x64`, ou HGPM le cherche en premier. Chaque paquet NuGet est verifie avec le SHA-512 epingle par le module. Le runtime est conserve dans `vendor-cache/avalonia`, sous une cle derivee de `Resources/AvaloniaPackages.json` : il n'est retelecharge que lorsque le module change de version d'Avalonia.

### Depot Flatpak hors ligne

SysD Manager et ses runtimes sont conserves dans `vendor-cache/flatpak`. `build-iso.sh` reconstruit ce depot depuis Flathub lorsqu'il est absent, lorsque sa date de construction est inconnue ou lorsqu'il a plus de 30 jours. La date de la derniere actualisation est enregistree dans `vendor-cache/flatpak.timestamp`.

Forcer l'actualisation, par exemple apres un correctif de securite du runtime GNOME :

```bash
REFRESH_FLATPAK=1 ./build-iso.sh
```

Changer le delai d'actualisation automatique, en jours :

```bash
FLATPAK_MAX_AGE_DAYS=7 ./build-iso.sh
```

Si Flathub est injoignable lors d'une actualisation automatique, le depot existant est conserve avec un avertissement. Avec `REFRESH_FLATPAK=1` ou sans depot existant, la construction s'arrete.

## Choisir une version des paquets HardenBox

Par defaut, `build-iso.sh` utilise la version definie dans `Packages/build-packages.sh`.

Pour imposer une autre version aux paquets HardenBox embarques :

```bash
PACKAGE_VERSION=1.3.0 ./build-iso.sh
```

Cette variable change la version des paquets HardenBox, pas la version mineure de Debian 13.x.

## Verifier l'ISO

Verifier la somme SHA256 :

```bash
sha256sum --check iso/HardenBox-<tag>-amd64.iso.sha256
```

Afficher le type de fichier :

```bash
file iso/HardenBox-<tag>-amd64.iso
```

Lister les paquets HardenBox prepares pour simple-cdd :

```bash
for package in local-packages/*.deb; do
    dpkg-deb --field "$package" Package Version Architecture
done
```

## Tester dans une machine virtuelle

Creez une machine virtuelle amd64, attachez `iso/HardenBox-<tag>-amd64.iso` au lecteur DVD virtuel et demarrez dessus.

Le menu de demarrage propose uniquement l'installation graphique. L'installateur utilise toujours la langue et la locale `fr_FR.UTF-8`, avec le clavier francais `fr(latin9)`.

Attention : le partitionnement est automatique. L'installateur efface entierement `/dev/sda` et cree une seule partition systeme avec la recette Debian `atomic`. N'attachez aucun disque contenant des donnees a conserver comme `/dev/sda`.

Pendant l'installation :

1. les comptes Debian sont crees automatiquement, sans question ;
2. choisissez un seul profil HardenBox ;
3. avec le profil `common`, aucune question HB-Common n'est posee ; l'assistant se lance a la premiere session GNOME ;
4. avec `sambaad-core` ou `sambaad-gui`, aucune question Samba AD n'est posee pendant l'installation ;
5. apres le redemarrage de `sambaad-core`, connectez-vous en console et lancez `sudo hb-common-config` ;
6. apres Common, utilisez SambaADPromo sous GNOME ou le service Web local en Core ;
7. terminez l'installation et redemarrez sur le disque.

L'analyse de supports d'installation CD ou DVD supplementaires est desactivee.

Lorsqu'il detecte `hb-common-config`, le `late_command` reporte le socle Common apres le premier redemarrage. Sous GNOME, l'assistant se lance automatiquement. Sur Samba AD Core, lancez-le depuis la console :

```bash
sudo hb-common-config
```

L'assistant configure le nom d'hote, l'adresse IPv4 statique, la passerelle, les DNS et SSH. La connexion peut etre coupee lorsque la nouvelle adresse est appliquee. Reconnectez-vous sur cette adresse avant de poursuivre.

Pour Samba AD Core, le service ecoute uniquement sur `127.0.0.1:9090`. Creez un tunnel avec `ssh -L 9090:127.0.0.1:9090 hardenbox@serveur`, lisez le jeton avec `sudo cat /var/lib/hardenbox/sambaad-web.token`, puis ouvrez `http://127.0.0.1:9090`.

Les GUI Samba AD proposent l'extension facultative du schema Exchange 2019 pendant la premiere promotion ou, lors d'un second lancement, comme unique operation. Il suffit de cocher l'option : les LDF sont lus dans `/usr/share/hardenbox/exchange-data`, rempli a partir de `Packages/HB-SambaAD/exchange-data` (copie du dossier `Setup/Data` du media Exchange) lors de la construction de l'ISO.

Suivre la configuration Common :

```bash
journalctl -fu hb-common-bootstrap.service
```

Suivre la configuration Samba AD Core :

```bash
journalctl -fu hb-sambaad-setup-web.service
```

## Configuration simple-cdd

Les points principaux de `simple-cdd.conf` sont :

```bash
CODENAME="trixie"
DI_CODENAME="trixie"
profiles="common sambaad-core sambaad-gui"
build_profiles="kernel-requirements adws-payload"
local_packages="$PWD/local-packages"
export ARCH="amd64"
export DISKTYPE="DVD"
```

`trixie` correspond a toute la branche Debian 13.x. Ne remplacez pas cette valeur par `13.6` ou un autre numero ponctuel.

Le profil de construction `kernel-requirements` force la presence de `zstd` sur le DVD. Debian Installer en a besoin pour generer l'initramfs, mais `debian-cd` l'ajoute apres la resolution initiale du miroir partiel de simple-cdd. Le profil `adws-payload` ajoute au DVD les dependances necessaires au service AD Web Services embarque.

## Construction automatique (GitHub Actions)

Le workflow `.github/workflows/build-iso.yml` construit l'ISO sur GitHub et la publie en pre-release.

### Declenchement

- **Manuel** : onglet *Actions* > *Build ISO* > *Run workflow*. Le champ facultatif `package_version` impose la version des paquets HardenBox ; la case `upload_artifact` ajoute l'ISO aux artefacts du workflow. La pre-release est nommee `iso-AAAAMMJJ-HHMM-<commit>`.
- **Etiquette** : pousser une etiquette `v*` construit l'ISO pour cette version. `v1.3.41` produit la pre-release `v1.3.41` et des paquets HardenBox en version `1.3.41`.

```bash
git tag v1.3.41
git push origin v1.3.41
```

### Deroulement

1. libere de l'espace sur le runner : la construction occupe environ 10 Go ;
2. recupere tout l'historique Git, utilise pour dater les paquets de facon reproductible ;
3. restaure `Distribution/vendor-cache` depuis le cache GitHub. La cle change chaque mois et depend de `build-iso.sh` ;
4. construit l'ISO dans un conteneur `debian:trixie` privilegie, avec `simple-cdd`, `xorriso`, `curl`, `flatpak`, `ostree`, `git` et `python3`. Le mode privilegie est requis par Flatpak, qui utilise `bubblewrap` pour installer SysD Manager et ses runtimes ;
5. recalcule la somme SHA256 avec un nom de fichier relatif ;
6. si l'option `upload_artifact` est cochee au lancement manuel, publie aussi l'ISO et sa somme comme artefact, conserve 3 jours. L'option est desactivee par defaut : l'ISO (1,7 Go) depasse le quota de stockage des artefacts d'un depot prive en offre gratuite (500 Mo), alors que les fichiers d'une release n'y sont pas comptes ;
7. liste les commits, avec leur message complet, depuis la derniere execution reussie du workflow. Lors de la premiere execution, ou si cet historique a ete reecrit, ce sont les 20 derniers commits. La liste apparait dans le resume de l'execution et dans les notes de la pre-release ;
8. cree la pre-release GitHub avec l'ISO, sa somme, le commit source et cette liste de modifications.

Le jeton du workflow est transmis a `check-updates.sh`, ce qui evite la limite de l'API GitHub anonyme. Une release GitHub refuse les fichiers de plus de 2 Gio : si l'ISO depasse un jour cette taille, seule sa somme est attachee, et il faut alors relancer le workflow avec `upload_artifact`.

### Prerequis du depot

- le workflow demande `contents: write` pour creer les releases. Si l'organisation limite les permissions des workflows, autorisez l'ecriture dans *Settings* > *Actions* > *General* > *Workflow permissions* ;
- la premiere execution, ou la premiere de chaque mois, telecharge le depot Flatpak complet depuis Flathub et dure plus longtemps.

## Nettoyage

Les repertoires suivants sont generes et ignores par Git :

```text
local-packages/
images/
iso/
tmp/
mirror/
vendor-cache/
```

`vendor-cache` conserve les ressources externes verifiees et le depot Flatpak. Le supprimer force leur telechargement complet a la prochaine construction.

Pour repartir d'une construction simple-cdd propre :

```bash
rm -rf local-packages images iso tmp mirror
```

Cette commande ne supprime ni les profils ni les sources dans `Packages`.

## Depannage

### simple-cdd absent

```text
ERREUR: simple-cdd est absent
```

Installez-le avec :

```bash
sudo apt update
sudo apt install simple-cdd
```

### Plusieurs versions d'un paquet

Si `Packages/dist` contient plusieurs versions du meme paquet, nettoyez les archives puis relancez :

```bash
rm -f ../Packages/dist/*.deb
./build-iso.sh
```

### Journal de construction

Pour lancer directement simple-cdd avec un journal detaille :

```bash
build-simple-cdd --conf simple-cdd.conf --dvd --force-preseed --verbose \
    --logfile "$PWD/simple-cdd-build.log"
```

### ISO non produite

Consultez le journal et verifiez l'acces aux miroirs :

```bash
wget --spider https://deb.debian.org/debian/
wget --spider https://security.debian.org/debian-security/
```

La machine de construction doit pouvoir telecharger les paquets de la suite `trixie`.
