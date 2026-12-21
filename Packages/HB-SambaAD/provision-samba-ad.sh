#!/usr/bin/env bash

set -Eeuo pipefail
IFS=$'\n\t'
umask 077

SCRIPT_NAME=${0##*/}
NON_INTERACTIVE=0
PASSWORD_STDIN=0
CLEANUP_PARTIAL=0
RESUME=0
DEPLOYMENT="forest"
REALM=""
DOMAIN=""
DOMAIN_ADMIN="Administrator"
DOMAIN_DNS=""
DC_HOSTNAME=""
NETWORK_INTERFACE=""
IP_ADDRESS=""
GATEWAY=""
DNS_FORWARDER="1.1.1.1"
ALLOWED_CIDR=""
FUNCTION_LEVEL="2016"
SAMBA_VERSION="4.24"
OPENRSAT_VERSION="0.4.519"
OPENRSAT_SHA256="9fdaf16329a38936e9ae5d1fac5a4e793f554ed781c5528de74ccbf541bfac6c"
ADMIN_PASSWORD="${SAMBA_ADMIN_PASSWORD:-}"
TLS_CERT_SOURCE=""
TLS_KEY_SOURCE=""
TLS_CA_SOURCE=""
ENABLE_MDB=1
ENABLE_SMB_HARDENING=1
ENABLE_WINBIND=1
ENABLE_AUDIT=1
ENABLE_TRUSTED_LDAPS=0
ENABLE_ONLINE_BACKUP=1
ENABLE_PASSWORD_CHECK=0
ENABLE_HIBP=0
ENABLE_OPENRSAT=0
ENABLE_POWERSHELL=0
ENABLE_HGPM=0
DNS_SERVERS=""
ENABLE_EXCHANGE_SCHEMA=0
EXCHANGE_LDF_DIR="/usr/share/hardenbox/exchange-data"
BACKUP_DIR=""
KEY_FILE=""
CREDENTIAL_DIR=""
OPENRSAT_FILE=""
MICROSOFT_REPO_FILE=""

cleanup() {
    ADMIN_PASSWORD=""
    unset SAMBA_ADMIN_PASSWORD
    [[ -z $KEY_FILE ]] || rm -f -- "$KEY_FILE"
    [[ -z $CREDENTIAL_DIR ]] || rm -rf -- "$CREDENTIAL_DIR"
    [[ -z $OPENRSAT_FILE ]] || rm -f -- "$OPENRSAT_FILE"
    [[ -z $MICROSOFT_REPO_FILE ]] || rm -f -- "$MICROSOFT_REPO_FILE"
}
trap cleanup EXIT

report_error() {
    local line=$1 command=$2 status=$3
    if [[ -n $ADMIN_PASSWORD ]]; then
        command=${command//"$ADMIN_PASSWORD"/'[MASQUE]'}
    fi
    printf 'ERREUR: statut %s a la ligne %s: %s\n' "$status" "$line" "$command" >&2
}
trap 'report_error "$LINENO" "$BASH_COMMAND" "$?"' ERR

log() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

die() {
    printf 'ERREUR: %s\n' "$*" >&2
    exit 1
}

# Ajoute un port TCP au pare-feu secop-hardening, dont le jeu de regles remplace
# /etc/nftables.conf (flush ruleset) : les ports Harden Box doivent y figurer.
secop_add_tcp_port() {
    local port=$1 conf=/etc/secop/hardening.conf current
    [[ -f $conf ]] || return 0
    current=$(sed -n 's/^SECOP_FIREWALL_TCP="\(.*\)"$/\1/p' "$conf" | tail -n 1)
    case ",$current," in *",$port,"*) return 0 ;; esac
    if grep -q '^SECOP_FIREWALL_TCP=' "$conf"; then
        sed -i "s/^SECOP_FIREWALL_TCP=.*/SECOP_FIREWALL_TCP=\"${current:+$current,}$port\"/" "$conf"
    else
        printf 'SECOP_FIREWALL_TCP="%s"\n' "$port" >>"$conf"
    fi
}

# Reessaie une commande jusqu'a ce qu'un service fraichement demarre reponde.
wait_until() {
    local timeout=$1 attempt
    shift
    for ((attempt = 1; attempt < timeout; attempt++)); do
        "$@" >/dev/null 2>&1 && return 0
        sleep 1
    done
    "$@"
}

usage() {
    cat <<EOF
Usage: sudo ./$SCRIPT_NAME [options]

Assistant de creation d'une foret ou d'ajout d'un DC Samba Active Directory sur Debian 13.
Sans option, une interface whiptail (ou texte) collecte les parametres.

Options non interactives:
  --non-interactive          N'affiche aucun wizard
    --offline                  Interdit tout acces aux depots en ligne
    --password-stdin           Lit le mot de passe Administrator sur l'entree standard
    --cleanup-partial          Supprime un provisionnement incomplet apres sauvegarde
    --resume                   Reprend la post-configuration d'un domaine provisionne
    --deployment forest|dc     Cree une foret ou ajoute un DC (defaut: forest)
  --realm DOMAINE.DNS        Royaume Kerberos, par exemple AD.EXEMPLE.FR
  --domain NETBIOS           Nom NetBIOS, par exemple EXEMPLE
    --domain-admin COMPTE      Compte autorise a joindre un DC (defaut: Administrator)
    --domain-dns IP            DNS/DC existant utilise pour decouvrir et joindre le domaine
  --hostname NOM             Nom court du DC (15 caracteres maximum)
  --dns-forwarder IP[,IP]    Redirecteurs DNS separes par espace ou virgule (defaut: 1.1.1.1)
  --dns-servers IP[,IP]      Serveurs DNS de ce controleur dans /etc/resolv.conf (3 au plus ;
                             defaut: 127.0.0.1 puis le premier redirecteur)
  --interface, --ip-address, --gateway, --allowed-cidr
                             Ignorees : le reseau n'est plus modifie et les ports AD
                             sont ouverts a toutes les sources.
  --function-level NIVEAU    2008_R2 ou 2016 (defaut: 2016)
  --hardening LISTE          Options separees par des virgules:
                                 mdb,smb,winbind,audit,ldaps,backup,
                                 password,hibp,openrsat,powershell,hgpm ou none
    --exchange-schema          Etend le schema avec les LDF Exchange apres la promotion
    --exchange-ldf-dir DIR     Dossier Setup/Data Exchange (defaut: /usr/share/hardenbox/exchange-data)
    --tls-cert FICHIER         Certificat PEM LDAPS emis pour le FQDN du DC
    --tls-key FICHIER          Cle privee PEM du certificat LDAPS
    --tls-ca FICHIER           Chaine PEM de l'autorite de certification
  -h, --help                 Affiche cette aide

En mode non interactif, le mot de passe Administrator doit etre fourni dans
la variable d'environnement SAMBA_ADMIN_PASSWORD. Il n'est jamais accepte en
argument afin de ne pas l'enregistrer dans l'historique du shell.
EOF
}

require_value() {
    [[ $# -ge 2 && -n $2 ]] || die "L'option $1 exige une valeur."
}

set_hardening_options() {
    local options=$1 option
    ENABLE_MDB=0
    ENABLE_SMB_HARDENING=0
    ENABLE_WINBIND=0
    ENABLE_AUDIT=0
    ENABLE_TRUSTED_LDAPS=0
    ENABLE_ONLINE_BACKUP=0
    ENABLE_PASSWORD_CHECK=0
    ENABLE_HIBP=0
    ENABLE_OPENRSAT=0
    ENABLE_POWERSHELL=0
    ENABLE_HGPM=0
    [[ $options == "none" ]] && return
    while IFS= read -r option; do
        case "$option" in
            mdb) ENABLE_MDB=1 ;;
            smb) ENABLE_SMB_HARDENING=1 ;;
            winbind) ENABLE_WINBIND=1 ;;
            audit) ENABLE_AUDIT=1 ;;
            ldaps) ENABLE_TRUSTED_LDAPS=1 ;;
            backup) ENABLE_ONLINE_BACKUP=1 ;;
            password) ENABLE_PASSWORD_CHECK=1 ;;
            hibp) ENABLE_HIBP=1; ENABLE_PASSWORD_CHECK=1 ;;
            openrsat) ENABLE_OPENRSAT=1 ;;
            powershell) ENABLE_POWERSHELL=1 ;;
            hgpm) ENABLE_HGPM=1; ENABLE_POWERSHELL=1 ;;
            *) die "Option de durcissement inconnue: $option" ;;
        esac
    done < <(tr ',' '\n' <<<"$options")
}

while (($#)); do
    case "$1" in
        --non-interactive) NON_INTERACTIVE=1; shift ;;
        --offline) HARDENBOX_OFFLINE=1; shift ;;
        --password-stdin) PASSWORD_STDIN=1; shift ;;
        --cleanup-partial) CLEANUP_PARTIAL=1; shift ;;
        --resume) RESUME=1; shift ;;
        --deployment) require_value "$@"; DEPLOYMENT=$2; shift 2 ;;
        --realm) require_value "$@"; REALM=$2; shift 2 ;;
        --domain) require_value "$@"; DOMAIN=$2; shift 2 ;;
        --domain-admin) require_value "$@"; DOMAIN_ADMIN=$2; shift 2 ;;
        --domain-dns) require_value "$@"; DOMAIN_DNS=$2; shift 2 ;;
        --hostname) require_value "$@"; DC_HOSTNAME=$2; shift 2 ;;
        --interface) require_value "$@"; NETWORK_INTERFACE=$2; shift 2 ;;
        --ip-address) require_value "$@"; IP_ADDRESS=$2; shift 2 ;;
        --gateway) require_value "$@"; GATEWAY=$2; shift 2 ;;
        --dns-forwarder) require_value "$@"; DNS_FORWARDER=$2; shift 2 ;;
        --allowed-cidr) require_value "$@"; ALLOWED_CIDR=$2; shift 2 ;;
        --dns-servers) require_value "$@"; DNS_SERVERS=$2; shift 2 ;;
        --function-level) require_value "$@"; FUNCTION_LEVEL=$2; shift 2 ;;
        --hardening) require_value "$@"; set_hardening_options "$2"; shift 2 ;;
        --exchange-schema) ENABLE_EXCHANGE_SCHEMA=1; shift ;;
        --exchange-ldf-dir) require_value "$@"; EXCHANGE_LDF_DIR=$2; shift 2 ;;
        --tls-cert) require_value "$@"; TLS_CERT_SOURCE=$2; shift 2 ;;
        --tls-key) require_value "$@"; TLS_KEY_SOURCE=$2; shift 2 ;;
        --tls-ca) require_value "$@"; TLS_CA_SOURCE=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) die "Option inconnue: $1" ;;
    esac
done

[[ $EUID -eq 0 ]] || die "Ce script doit etre execute en root."
install -d -o root -g root -m 0700 /var/log/hardenbox
LOG_FILE=/var/log/hardenbox/provision-samba-ad.log
exec > >(tee -a "$LOG_FILE") 2> >(tee -a "$LOG_FILE" >&2)
log "Journal complet: $LOG_FILE"
if ((ENABLE_EXCHANGE_SCHEMA)); then
    [[ -x /usr/sbin/exchange-schema-upgrade ]] || \
        die "exchange-schema-upgrade est absent. Reinstallez le paquet hb-sambaad."
    [[ -d $EXCHANGE_LDF_DIR ]] || \
        die "Dossier LDF Exchange introuvable: $EXCHANGE_LDF_DIR"
    find "$EXCHANGE_LDF_DIR" -maxdepth 1 -type f -iname 'PostWindows2003_schema*.ldf' -print -quit \
        | grep -q . || die "Aucun fichier PostWindows2003_schema*.ldf dans $EXCHANGE_LDF_DIR. Copiez Setup/Data d'Exchange dans Packages/HB-SambaAD/exchange-data puis reconstruisez l'ISO."
fi
if ((PASSWORD_STDIN)); then
    ((NON_INTERACTIVE)) || die "--password-stdin exige --non-interactive."
    IFS= read -r ADMIN_PASSWORD || die "Impossible de lire le mot de passe sur l'entree standard."
fi
[[ $DEPLOYMENT == "forest" || $DEPLOYMENT == "dc" ]] || \
    die "Le deploiement doit etre forest ou dc."
[[ -r /etc/os-release ]] || die "Impossible d'identifier le systeme."
# shellcheck disable=SC1091
source /etc/os-release
[[ ${ID:-} == "debian" && ${VERSION_ID:-} == "13" ]] || \
    die "Ce script est reserve a Debian 13 (detecte: ${PRETTY_NAME:-inconnu})."

memory_mib=$(awk '/^MemTotal:/ {printf "%d", $2 / 1024}' /proc/meminfo)
cpu_count=$(nproc)
disk_free_gib=$(df --output=avail -BG / | awk 'NR == 2 {gsub(/G/, "", $1); print $1}')
((memory_mib >= 4096)) || log "AVERTISSEMENT: ${memory_mib} Mio de RAM detectes; le document recommande au moins 4 Gio."
((cpu_count >= 4)) || log "AVERTISSEMENT: $cpu_count vCPU detectes; le document recommande au moins 4 vCPU."
((disk_free_gib >= 10)) || log "AVERTISSEMENT: ${disk_free_gib} Gio libres sur /; le document recommande au moins 10 Gio."

((CLEANUP_PARTIAL == 0 || RESUME == 0)) || die "--cleanup-partial et --resume sont incompatibles."
# Les GPO par defaut d'une nouvelle foret sont creees vides par samba-tool : elles
# sont remises a l'etat Windows apres la promotion, comme lors d'une reprise (#14).
if ((RESUME)) || [[ $DEPLOYMENT == "forest" ]]; then
    [[ -x /usr/sbin/samba-dcgpofix ]] || \
        die "samba-dcgpofix est absent. Reinstallez le paquet hb-sambaad."
fi

if [[ -e /var/lib/samba/private/sam.ldb ]]; then
    if samba-tool domain level show >/dev/null 2>&1; then
        ((RESUME)) || die \
            "Un controleur Samba AD provisionne existe deja. Utilisez --resume pour terminer sa post-configuration."
        log "Domaine existant valide: reprise de la post-configuration sans reprovisionnement."
    else
        ((CLEANUP_PARTIAL)) || die \
            "Un provisionnement Samba incomplet existe. Verifiez son etat, puis relancez avec --cleanup-partial pour le sauvegarder et le supprimer."

        partial_backup="/root/samba-partial-backup-$(date '+%Y%m%d-%H%M%S')"
        install -d -m 0700 "$partial_backup"
        systemctl stop samba-ad-dc samba winbind nmbd smbd 2>/dev/null || true
        for partial_path in /var/lib/samba /var/cache/samba /etc/samba /etc/krb5.keytab; do
            if [[ -e $partial_path ]]; then
                partial_destination="$partial_backup/${partial_path#/}"
                install -d "$(dirname "$partial_destination")"
                cp -a -- "$partial_path" "$partial_destination"
            fi
        done
        rm -rf /var/lib/samba /var/cache/samba /run/samba
        rm -f /etc/samba/smb.conf /etc/krb5.keytab
        log "Provisionnement incomplet sauvegarde dans $partial_backup puis nettoye."
    fi
elif ((RESUME)); then
    die "--resume exige un domaine deja provisionne."
fi

if ((RESUME)); then
    REALM=$(testparm -s --parameter-name='realm' 2>/dev/null | tr '[:lower:]' '[:upper:]')
    DOMAIN=$(testparm -s --parameter-name='workgroup' 2>/dev/null | tr '[:lower:]' '[:upper:]')
    DC_HOSTNAME=$(testparm -s --parameter-name='netbios name' 2>/dev/null | tr '[:upper:]' '[:lower:]')
    [[ -n $REALM && -n $DOMAIN && -n $DC_HOSTNAME ]] || \
        die "Impossible de lire l'identite du domaine existant pour la reprise."
    # La reprise conserve les redirecteurs choisis lors de la promotion.
    existing_forwarder=$(testparm -s --parameter-name='dns forwarder' 2>/dev/null || true)
    [[ -z $existing_forwarder ]] || DNS_FORWARDER=$existing_forwarder
fi

if [[ ${HARDENBOX_OFFLINE:-0} != 1 ]] && ((NON_INTERACTIVE == 0)) && \
    [[ -t 0 && -t 1 ]] && ! command -v whiptail >/dev/null 2>&1; then
    log "Installation de whiptail pour l'interface du wizard"
    if ! (apt-get update && apt-get install -y --no-install-recommends whiptail); then
        log "Whiptail indisponible; poursuite avec l'assistant en mode texte."
    fi
fi

default_interface=$(ip -4 route show default 2>/dev/null | awk 'NR == 1 {print $5}')
default_gateway=$(ip -4 route show default 2>/dev/null | awk 'NR == 1 {print $3}')
default_ip=""
if [[ -n $default_interface ]]; then
    default_ip=$(ip -o -4 address show dev "$default_interface" scope global 2>/dev/null | awk 'NR == 1 {print $4}')
fi

has_whiptail() {
    [[ -t 0 && -t 1 ]] && command -v whiptail >/dev/null 2>&1
}

ipv4_to_integer() {
    local address=$1 first second third fourth
    IFS=. read -r first second third fourth <<<"$address"
    [[ $first =~ ^[0-9]+$ && $second =~ ^[0-9]+$ && \
       $third =~ ^[0-9]+$ && $fourth =~ ^[0-9]+$ ]] || return 1
    ((10#$first <= 255 && 10#$second <= 255 && 10#$third <= 255 && 10#$fourth <= 255)) || return 1
    printf '%u' "$(((10#$first << 24) | (10#$second << 16) | (10#$third << 8) | 10#$fourth))"
}

validate_ipv4_cidr() {
    local value=$1 address prefix extra
    IFS=/ read -r address prefix extra <<<"$value"
    [[ -z $extra && $prefix =~ ^[0-9]+$ ]] || return 1
    ((prefix >= 1 && prefix <= 32)) || return 1
    ipv4_to_integer "$address" >/dev/null
}

network_from_cidr() {
    local value=$1 address prefix integer mask network
    IFS=/ read -r address prefix <<<"$value"
    integer=$(ipv4_to_integer "$address") || return 1
    mask=$(((0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF))
    network=$((integer & mask))
    printf '%d.%d.%d.%d/%d' \
        "$(((network >> 24) & 255))" "$(((network >> 16) & 255))" \
        "$(((network >> 8) & 255))" "$((network & 255))" "$prefix"
}

ask_value() {
    local variable=$1 title=$2 prompt=$3 default_value=$4 value
    if has_whiptail; then
        value=$(whiptail --title "$title" --inputbox "$prompt" 10 72 "$default_value" 3>&1 1>&2 2>&3) || exit 1
    else
        read -r -p "$prompt [$default_value] : " value
        value=${value:-$default_value}
    fi
    printf -v "$variable" '%s' "$value"
}

ask_password() {
    local first second
    while true; do
        if has_whiptail; then
            first=$(whiptail --title "Mot de passe du domaine" --passwordbox \
                "Mot de passe du compte Administrator (14 caracteres minimum)." 10 72 3>&1 1>&2 2>&3) || exit 1
            second=$(whiptail --title "Confirmation" --passwordbox \
                "Confirmez le mot de passe Administrator." 10 72 3>&1 1>&2 2>&3) || exit 1
        else
            read -r -s -p "Mot de passe Administrator : " first; printf '\n'
            read -r -s -p "Confirmation : " second; printf '\n'
        fi
        if [[ $first == "$second" ]]; then
            ADMIN_PASSWORD=$first
            return
        fi
        has_whiptail && whiptail --msgbox "Les mots de passe sont differents." 8 50
        has_whiptail || printf 'Les mots de passe sont differents.\n' >&2
    done
}

confirm() {
    local title=$1 message=$2 answer
    if has_whiptail; then
        whiptail --title "$title" --yesno "$message" 20 78
    else
        read -r -p "$message [oui/NON] : " answer
        [[ ${answer,,} == "oui" || ${answer,,} == "o" ]]
    fi
}

ask_hardening_options() {
    local selections selection
    if has_whiptail; then
        selections=$(whiptail --title "Options de durcissement" --checklist \
            "Selectionnez les fonctions a appliquer. Espace coche ou decoche une option." \
            24 82 13 \
            mdb "Backend LMDB/MDB pour un nouveau domaine" ON \
            smb "Durcissement SMB, NTLM, NetBIOS et impression" ON \
            winbind "Integration Winbind dans NSS et PAM" ON \
            audit "Journaux d'audit AD et SYSVOL" ON \
            backup "Sauvegarde AD en ligne apres validation" ON \
            ldaps "Certificat LDAPS approuve fourni en PEM" OFF \
            password "Controle local renforce des mots de passe" OFF \
            hibp "Refuser les mots de passe compromis via HIBP" OFF \
            openrsat "Installer OpenRSAT et ses dependances GTK" OFF \
            powershell "Installer PowerShell Core depuis Microsoft" OFF \
            3>&1 1>&2 2>&3) || exit 1
        selections=${selections//\"/}
        selections=${selections// /,}
        [[ -n $selections ]] && set_hardening_options "$selections" || set_hardening_options none
    else
        confirm "Durcissement" "Utiliser le backend LMDB/MDB ?" || ENABLE_MDB=0
        confirm "Durcissement" "Appliquer le durcissement SMB et NTLM ?" || ENABLE_SMB_HARDENING=0
        confirm "Durcissement" "Integrer Winbind dans NSS et PAM ?" || ENABLE_WINBIND=0
        confirm "Durcissement" "Activer les journaux d'audit Samba ?" || ENABLE_AUDIT=0
        confirm "Durcissement" "Creer une sauvegarde AD en ligne ?" || ENABLE_ONLINE_BACKUP=0
        confirm "Durcissement" "Installer un certificat LDAPS approuve ?" && ENABLE_TRUSTED_LDAPS=1
        confirm "Durcissement" "Activer le controle local renforce des mots de passe ?" && ENABLE_PASSWORD_CHECK=1
        if confirm "Durcissement" "Verifier aussi les mots de passe avec Have I Been Pwned ?"; then
            ENABLE_HIBP=1
            ENABLE_PASSWORD_CHECK=1
        fi
        confirm "Administration" "Installer OpenRSAT et ses dependances GTK ?" && ENABLE_OPENRSAT=1
        confirm "Administration" "Installer PowerShell Core depuis Microsoft ?" && ENABLE_POWERSHELL=1
        if confirm "Administration" "Installer Harden Group Policy Management (HGPM) ?"; then
            ENABLE_HGPM=1
            ENABLE_POWERSHELL=1
        fi
    fi
    return 0
}

if ((NON_INTERACTIVE == 0)); then
    if has_whiptail; then
        if [[ $DEPLOYMENT == "forest" ]]; then
            deployment_message="Cet assistant cree le PREMIER controleur d'une nouvelle foret."
        else
            deployment_message="Cet assistant ajoute un controleur a un domaine Active Directory existant."
        fi
        whiptail --title "Provisionnement Samba AD" --msgbox \
            "$deployment_message\n\nUne sauvegarde de la configuration sera creee avant modification." 13 76
    fi
    ask_value REALM "Domaine Active Directory" \
        "Nom DNS du domaine (evitez .local) :" "${REALM:-ad.exemple.fr}"
    REALM=${REALM^^}
    suggested_domain=${REALM%%.*}
    ask_value DOMAIN "Nom NetBIOS" \
        "Nom court NetBIOS du domaine :" "${DOMAIN:-${suggested_domain^^}}"
    if [[ $DEPLOYMENT == "dc" ]]; then
        ask_value DOMAIN_ADMIN "Compte du domaine" \
            "Compte autorise a ajouter un controleur de domaine :" "$DOMAIN_ADMIN"
        ask_value DOMAIN_DNS "DNS du domaine" \
            "Adresse IPv4 d'un DNS/controleur existant :" "$DOMAIN_DNS"
    fi
    ask_value DC_HOSTNAME "Controleur de domaine" \
        "Nom court du serveur (15 caracteres maximum) :" "${DC_HOSTNAME:-dc1}"
    ask_value DNS_FORWARDER "DNS externe" \
        "Redirecteurs DNS utilises par Samba :" "$DNS_FORWARDER"
    ask_hardening_options
    if ((ENABLE_TRUSTED_LDAPS)); then
        ask_value TLS_CERT_SOURCE "Certificat LDAPS" "Chemin du certificat PEM du DC :" "$TLS_CERT_SOURCE"
        ask_value TLS_KEY_SOURCE "Cle LDAPS" "Chemin de la cle privee PEM :" "$TLS_KEY_SOURCE"
        ask_value TLS_CA_SOURCE "Autorite LDAPS" "Chemin de la chaine CA PEM :" "$TLS_CA_SOURCE"
    fi
    [[ -n $ADMIN_PASSWORD ]] || ask_password
fi

REALM=${REALM^^}
DOMAIN=${DOMAIN^^}
DC_HOSTNAME=${DC_HOSTNAME,,}
# Pour un DC supplementaire, le nom NetBIOS est lu dans le domaine apres la
# jonction (#14) : une valeur provisoire suffit d'ici la.
if [[ $DEPLOYMENT == "dc" && -z $DOMAIN && -n $REALM ]]; then
    DOMAIN=${REALM%%.*}
    DOMAIN=${DOMAIN:0:15}
fi

[[ -n $REALM && -n $DOMAIN && -n $DC_HOSTNAME && -n $DNS_FORWARDER ]] || \
    die "Tous les parametres sont obligatoires. Consultez --help."
[[ $DOMAIN =~ ^[A-Z0-9][A-Z0-9-]{0,14}$ ]] || \
    die "Nom NetBIOS invalide: $DOMAIN (15 caracteres maximum, lettres, chiffres et tirets)."
# Le reseau est configure avant la promotion (assistant Common) et n'est plus
# modifie ici (#14) : l'adresse du serveur est celle de la route par defaut.
NETWORK_INTERFACE=$(ip -4 route show default 2>/dev/null | awk 'NR == 1 {print $5}')
[[ -n $NETWORK_INTERFACE ]] || die "Aucune route par defaut : configurez le reseau avant la promotion."
IP_ADDRESS=$(ip -o -4 address show dev "$NETWORK_INTERFACE" scope global 2>/dev/null | awk 'NR == 1 {print $4}')
[[ -n $IP_ADDRESS ]] || die "Aucune adresse IPv4 sur $NETWORK_INTERFACE."
[[ -n $ADMIN_PASSWORD ]] || die "Definissez SAMBA_ADMIN_PASSWORD en mode non interactif."
if [[ $DEPLOYMENT == "dc" ]]; then
    [[ -n $DOMAIN_ADMIN && -n $DOMAIN_DNS ]] || \
        die "L'ajout d'un DC exige --domain-admin et --domain-dns."
fi
[[ $REALM == *.* && $REALM != *.LOCAL ]] || die "Le realm doit etre un domaine DNS et ne doit pas finir par .local."
[[ $REALM =~ ^[A-Z0-9]([A-Z0-9.-]*[A-Z0-9])$ ]] || die "Realm invalide: $REALM"
[[ $DOMAIN =~ ^[A-Z0-9][A-Z0-9-]{0,14}$ ]] || die "Nom NetBIOS invalide (1 a 15 caracteres)."
[[ $DC_HOSTNAME =~ ^[a-z0-9][a-z0-9-]{0,14}$ ]] || die "Nom d'hote invalide (1 a 15 caracteres)."
[[ $FUNCTION_LEVEL == "2008_R2" || $FUNCTION_LEVEL == "2016" ]] || die "Niveau fonctionnel invalide."
if [[ -n $TLS_CERT_SOURCE || -n $TLS_KEY_SOURCE || -n $TLS_CA_SOURCE ]]; then
    ENABLE_TRUSTED_LDAPS=1
fi
if ((ENABLE_TRUSTED_LDAPS)); then
    [[ -n $TLS_CERT_SOURCE && -n $TLS_KEY_SOURCE && -n $TLS_CA_SOURCE ]] || \
        die "Le durcissement LDAPS exige --tls-cert, --tls-key et --tls-ca."
    [[ -r $TLS_CERT_SOURCE && -r $TLS_KEY_SOURCE && -r $TLS_CA_SOURCE ]] || \
        die "Un des fichiers TLS est absent ou illisible."
fi
IFS=' ' read -r -a dns_forwarders <<<"${DNS_FORWARDER//,/ }"
((${#dns_forwarders[@]})) || die "Au moins un redirecteur DNS est requis."
for dns_forwarder in "${dns_forwarders[@]}"; do
    ipv4_to_integer "$dns_forwarder" >/dev/null || die "Redirecteur DNS IPv4 invalide: $dns_forwarder"
    # Samba ne doit pas se rediriger vers lui-meme.
    [[ $dns_forwarder != 127.* && $dns_forwarder != "${IP_ADDRESS%/*}" ]] || \
        die "Le redirecteur DNS ne peut pas etre ce controleur: $dns_forwarder"
done
DNS_FORWARDER=$(IFS=' '; printf '%s' "${dns_forwarders[*]}")
# Serveurs DNS du controleur lui-meme (#14) : lui-meme et les autres DC, par exemple.
IFS=' ' read -r -a dns_servers <<<"${DNS_SERVERS//,/ }"
((${#dns_servers[@]} <= 3)) || die "Trois serveurs DNS au plus dans /etc/resolv.conf."
for dns_server in "${dns_servers[@]}"; do
    ipv4_to_integer "$dns_server" >/dev/null || die "Serveur DNS IPv4 invalide: $dns_server"
done
((${#dns_servers[@]})) || dns_servers=(127.0.0.1 "${dns_forwarders[0]}")
if [[ $DEPLOYMENT == "dc" ]]; then
    ipv4_to_integer "$DOMAIN_DNS" >/dev/null || die "DNS du domaine invalide: $DOMAIN_DNS"
fi

if [[ $DEPLOYMENT == "forest" ]] && { ((${#ADMIN_PASSWORD} < 14)) || \
   [[ ! $ADMIN_PASSWORD =~ [A-Z] || ! $ADMIN_PASSWORD =~ [a-z] || \
      ! $ADMIN_PASSWORD =~ [0-9] || ! $ADMIN_PASSWORD =~ [^A-Za-z0-9] ]]; }; then
    die "Le mot de passe doit avoir au moins 14 caracteres, avec majuscule, minuscule, chiffre et symbole."
fi

if [[ $DEPLOYMENT == "dc" ]]; then
    log "Verification DNS du domaine $REALM via $DOMAIN_DNS"
    host -W 3 -t SOA "${REALM,,}" "$DOMAIN_DNS" >/dev/null || \
        die "La zone DNS ${REALM,,} est introuvable via $DOMAIN_DNS."
    host -W 3 -t SRV "_ldap._tcp.dc._msdcs.${REALM,,}" "$DOMAIN_DNS" >/dev/null || \
        die "Les controleurs LDAP du domaine sont introuvables via $DOMAIN_DNS."
    host -W 3 -t SRV "_kerberos._tcp.${REALM,,}" "$DOMAIN_DNS" >/dev/null || \
        die "Le service Kerberos du domaine est introuvable via $DOMAIN_DNS."
fi

if [[ ${HARDENBOX_OFFLINE:-0} == 1 ]] && ((ENABLE_HIBP)); then
    log "HIBP desactive: ce controle exige un service web externe."
    ENABLE_HIBP=0
fi

FQDN="$DC_HOSTNAME.${REALM,,}"
SERVER_IP=${IP_ADDRESS%/*}
if ((RESUME)); then
    existing_realm=$(testparm -s --parameter-name='realm' 2>/dev/null | tr '[:lower:]' '[:upper:]')
    existing_domain=$(testparm -s --parameter-name='workgroup' 2>/dev/null | tr '[:lower:]' '[:upper:]')
    [[ $REALM == "$existing_realm" && $DOMAIN == "$existing_domain" ]] || \
        die "Les parametres de reprise ne correspondent pas au domaine existant."
fi
selected_hardening="MDB=$ENABLE_MDB, SMB=$ENABLE_SMB_HARDENING, Winbind=$ENABLE_WINBIND, Audit=$ENABLE_AUDIT, LDAPS=$ENABLE_TRUSTED_LDAPS, Sauvegarde=$ENABLE_ONLINE_BACKUP, MotsDePasse=$ENABLE_PASSWORD_CHECK, HIBP=$ENABLE_HIBP, OpenRSAT=$ENABLE_OPENRSAT, PowerShell=$ENABLE_POWERSHELL, HGPM=$ENABLE_HGPM"
operation_label="Nouvelle foret Samba AD"
[[ $DEPLOYMENT == "forest" ]] || operation_label="Nouveau controleur du domaine existant"
summary="$operation_label\n\nRealm : $REALM\nNetBIOS : $DOMAIN\nDC : $FQDN\nIP : $IP_ADDRESS ($NETWORK_INTERFACE, inchangee)\nDNS externe : $DNS_FORWARDER\nNiveau fonctionnel : $FUNCTION_LEVEL\nDurcissement : $selected_hardening\n\nATTENTION : le DNS local, Samba, le pare-feu (ports AD ouverts a toutes les sources) et Chrony seront modifies."

if ((NON_INTERACTIVE == 0)); then
    confirm "Confirmation finale" "$summary\n\nLancer le provisionnement ?" || die "Operation annulee."
else
    log "Deploiement non interactif de $FQDN pour le domaine $REALM ($DEPLOYMENT)"
fi

backup_once() {
    local path=$1 relative
    [[ -e $path || -L $path ]] || return 0
    relative=${path#/}
    install -d "$BACKUP_DIR/$(dirname "$relative")"
    cp -a -- "$path" "$BACKUP_DIR/$relative"
}

# Principal Kerberos du compte saisi (DOMAINE\compte, compte ou compte@domaine) :
# le royaume s'ecrit en majuscules, sinon kinit ne trouve pas de KDC pour
# "compte@domaine.fr" alors que krb5.conf declare DOMAINE.FR (#16).
kerberos_principal_of() {
    local account=${1##*\\} account_realm
    if [[ $account == *@* ]]; then
        account_realm=${account##*@}
        printf '%s@%s' "${account%@*}" "${account_realm^^}"
    else
        printf '%s@%s' "$account" "$REALM"
    fi
}

install_content() {
    local path=$1 mode=$2 temporary
    temporary=$(mktemp)
    cat >"$temporary"
    install -D -o root -g root -m "$mode" "$temporary" "$path"
    rm -f "$temporary"
}

BACKUP_DIR="/root/samba-ad-backup-$(date '+%Y%m%d-%H%M%S')"
install -d -m 0700 "$BACKUP_DIR"
for path in /etc/hostname /etc/hosts /etc/resolv.conf /etc/samba/smb.conf \
    /etc/krb5.conf /etc/nftables.conf /etc/chrony/chrony.conf \
    /etc/NetworkManager/NetworkManager.conf /etc/network/interfaces \
    /etc/nsswitch.conf; do
    backup_once "$path"
done

log "Configuration du nom d'hote et de /etc/hosts"
if [[ ${HARDENBOX_INSTALLER:-0} != 1 ]]; then
    hostnamectl set-hostname "$FQDN"
fi
printf '%s\n' "$FQDN" >/etc/hostname
if grep -qE "^[[:space:]]*$SERVER_IP[[:space:]]" /etc/hosts; then
    sed -i -E "s|^[[:space:]]*$SERVER_IP[[:space:]].*$|$SERVER_IP $FQDN $DC_HOSTNAME|" /etc/hosts
else
    printf '%s %s %s\n' "$SERVER_IP" "$FQDN" "$DC_HOSTNAME" >>/etc/hosts
fi

if [[ $DEPLOYMENT == "dc" ]]; then
    rm -f /etc/resolv.conf
    install_content /etc/resolv.conf 0644 <<EOF
search ${REALM,,}
nameserver $DOMAIN_DNS
EOF
fi

export DEBIAN_FRONTEND=noninteractive

# Hors ligne, seuls les paquets absents sont installes depuis le support local.
# apt-get install met a jour un paquet deja installe vers la version des depots
# en ligne : avec --no-download, une mise a jour de securite publiee apres la
# construction de l'ISO (krb5 deb13u2, #16) faisait echouer la promotion.
# Si le support local ne suffit pas, l'installation se poursuit en ligne.
install_packages() {
    local package missing=()
    if [[ ${HARDENBOX_OFFLINE:-0} == 1 ]]; then
        for package in "$@"; do
            [[ $(dpkg-query -W -f='${db:Status-Abbrev}' "$package" 2>/dev/null) == ii* ]] || \
                missing+=("$package")
        done
        ((${#missing[@]})) || return 0
        if apt-get install -y --no-download --no-install-recommends "${missing[@]}"; then
            return 0
        fi
        log "Paquets absents du support local (${missing[*]}): installation en ligne"
    else
        missing=("$@")
    fi
    apt-get update
    apt-get install -y --no-install-recommends "${missing[@]}"
}

packages=(samba samba-ad-dc samba-ad-provision tdb-tools lmdb-utils winbind libnss-winbind krb5-user smbclient ldb-tools python3-cryptography)
((ENABLE_WINBIND == 0)) || packages+=(libpam-winbind)
if [[ ${HARDENBOX_OFFLINE:-0} == 1 ]]; then
    log "Installation hors ligne des paquets Samba fournis par le CD-ROM"
else
    log "Installation des paquets Samba Debian"
fi
install_packages ca-certificates chrony bind9-dnsutils nftables python3 "${packages[@]}"

schema_directory=/usr/share/samba/setup/ad-schema
for schema_kind in Attributes Classes; do
    schema_source=$schema_directory/AD_DS_${schema_kind}_Windows_Server_v1903.ldf
    schema_target=$schema_directory/AD_DS_${schema_kind}__Windows_Server_v1903.ldf
    if [[ -r $schema_source && ! -e $schema_target ]]; then
        ln -s "${schema_source##*/}" "$schema_target"
    fi
    [[ -r $schema_target ]] || \
        die "Schema Samba AD v1903 absent: $schema_target"
done

if ((ENABLE_OPENRSAT)); then
    [[ $(dpkg --print-architecture) == "amd64" ]] || \
        die "L'installation OpenRSAT automatisee prend actuellement en charge Debian amd64 uniquement."
    log "Verification d'OpenRSAT fourni par le CD-ROM"
    install_packages libgtk2.0-0t64 gtk2-engines-murrine gtk2-engines-pixbuf openrsat
    [[ -x /opt/openrsat/OpenRSAT ]] || die "Executable OpenRSAT introuvable apres installation."
    install -d -o root -g root -m 0755 /usr/local/bin /usr/local/libexec
    cat >/usr/local/libexec/hardenbox-openrsat <<'EOF'
#!/bin/sh
unset GTK_MODULES
exec /opt/openrsat/OpenRSAT "$@"
EOF
    chmod 0755 /usr/local/libexec/hardenbox-openrsat
    ln -sfn /usr/local/libexec/hardenbox-openrsat /usr/local/bin/openrsat
    ln -sfn /usr/local/libexec/hardenbox-openrsat /usr/local/bin/OpenRSAT
    if [[ -f /usr/share/applications/OpenRSAT.desktop ]]; then
        sed -i 's|^Exec=.*|Exec=/usr/local/libexec/hardenbox-openrsat|' \
            /usr/share/applications/OpenRSAT.desktop
    fi
    command -v update-desktop-database >/dev/null 2>&1 && \
        update-desktop-database /usr/share/applications || true
fi

if ((ENABLE_POWERSHELL)); then
    log "Verification de PowerShell Core fourni par le CD-ROM"
    install_packages powershell
    pwsh --noninteractive --nologo --command '$PSVersionTable.PSVersion.ToString()'
fi

# Harden Group Policy Management : module embarque par hb-sambaad, installe a la
# demande pour tous les utilisateurs, avec un raccourci sur les bureaux (#14).
if ((ENABLE_HGPM)); then
    log "Installation de Harden Group Policy Management (HGPM)"
    hgpm_source=/usr/share/hardenbox/powershell-modules/HGPM
    hgpm_target=/usr/local/share/powershell/Modules/HGPM
    [[ -d $hgpm_source ]] || die "Module HGPM absent de $hgpm_source. Reinstallez le paquet hb-sambaad."
    install -d -o root -g root -m 0755 /usr/local/share/powershell/Modules
    rm -rf -- "$hgpm_target"
    cp -a -- "$hgpm_source" "$hgpm_target"
    chown -R root:root "$hgpm_target"
    # Icone fournie par le module, rangee comme lui dans un dossier de version
    # (HGPM/<version>/Resources/hgpm.png), designee par son chemin.
    hgpm_icon=/usr/share/pixmaps/harden-gpm.png
    hgpm_png=$(find "$hgpm_target" -maxdepth 3 -type f -path '*/Resources/hgpm.png' -print -quit)
    if [[ -n $hgpm_png ]]; then
        install -o root -g root -m 0644 "$hgpm_png" "$hgpm_icon"
    else
        log "AVERTISSEMENT: icone Resources/hgpm.png absente du module HGPM"
        hgpm_icon=preferences-system
    fi
    install_content /usr/share/applications/harden-gpm.desktop 0644 <<EOF
[Desktop Entry]
Type=Application
Name=Harden GPM
Comment=Harden Group Policy Management : lanceur des consoles de strategies de groupe
Exec=pwsh -NoLogo -NoProfile -Command "Import-Module HGPM; Start-HGPM"
Icon=$hgpm_icon
Terminal=false
Categories=System;
EOF
    while IFS=: read -r desktop_user _ desktop_uid _ _ desktop_home _; do
        ((desktop_uid >= 1000 && desktop_uid < 60000)) || continue
        [[ -d $desktop_home ]] || continue
        desktop_dir=$(runuser -u "$desktop_user" -- xdg-user-dir DESKTOP 2>/dev/null || true)
        [[ -n $desktop_dir && $desktop_dir != "$desktop_home" ]] || desktop_dir="$desktop_home/Bureau"
        install -d -o "$desktop_user" -g "$desktop_user" -m 0755 "$desktop_dir"
        install -o "$desktop_user" -g "$desktop_user" -m 0755 \
            /usr/share/applications/harden-gpm.desktop "$desktop_dir/harden-gpm.desktop"
        # La session est souvent deja ouverte (SambaADPromo) : le raccourci est
        # approuve tout de suite, hardenbox-desktop-trust ne le faisant qu'a la connexion.
        session_bus="/run/user/$desktop_uid/bus"
        if [[ -S $session_bus ]]; then
            runuser -u "$desktop_user" -- env DBUS_SESSION_BUS_ADDRESS="unix:path=$session_bus" \
                gio set -t string "$desktop_dir/harden-gpm.desktop" metadata::trusted true 2>/dev/null || true
        fi
    done </etc/passwd
fi

if ((ENABLE_WINBIND)); then
    sed -i -E '/^passwd:/ { /(^|[[:space:]])winbind([[:space:]]|$)/! s/[[:space:]]*$/ winbind/; }' /etc/nsswitch.conf
    sed -i -E '/^group:/ { /(^|[[:space:]])winbind([[:space:]]|$)/! s/[[:space:]]*$/ winbind/; }' /etc/nsswitch.conf
fi

log "Arret des services Samba incompatibles"
if [[ ${HARDENBOX_INSTALLER:-0} == 1 ]]; then
    systemctl disable samba winbind nmbd smbd 2>/dev/null || true
else
    systemctl disable --now samba winbind nmbd smbd 2>/dev/null || true
fi
systemctl mask winbind nmbd smbd
systemctl unmask samba samba-ad-dc
if [[ ${HARDENBOX_INSTALLER:-0} != 1 ]]; then
    systemctl daemon-reload
fi

if ((RESUME == 0)); then
    partial_state=0
    for path in /etc/samba/smb.conf /var/lib/samba/private/secrets.tdb \
        /var/lib/samba/private/passdb.tdb /var/lib/samba/sysvol; do
        [[ ! -e $path ]] || partial_state=1
    done
    if ((partial_state)); then
        ((CLEANUP_PARTIAL)) || die \
            "Un etat Samba existant doit etre sauvegarde avec --cleanup-partial avant la promotion."
        log "Sauvegarde et nettoyage de l'etat Samba existant"
        for path in /etc/samba /var/lib/samba /var/cache/samba; do
            backup_once "$path"
        done
        rm -rf /etc/samba /var/lib/samba /var/cache/samba /run/samba
    fi

    if [[ -s /etc/samba/smb.conf ]]; then
        rm -f /etc/samba/smb.conf
    fi

    log "Preparation de l'arborescence Samba"
    install -d -o root -g root -m 0755 \
        /etc/samba /var/lib/samba /var/cache/samba /run/samba

    if [[ $DEPLOYMENT == "forest" ]]; then
        log "Provisionnement de la foret $REALM"
        provision_options=(
            --realm="$REALM"
            --domain="$DOMAIN"
            --host-name="$DC_HOSTNAME"
            --host-ip="$SERVER_IP"
            --server-role=dc
            --dns-backend=SAMBA_INTERNAL
            --function-level="$FUNCTION_LEVEL"
            --adminpass="$ADMIN_PASSWORD"
        )
        ((ENABLE_MDB == 0)) || provision_options+=(--backend-store=mdb)
        if [[ $FUNCTION_LEVEL == "2016" ]]; then
            provision_options+=(--option="ad dc functional level = 2016")
        fi
        samba-tool domain provision "${provision_options[@]}"
    else
        log "Ajout de $FQDN comme controleur du domaine $REALM"
        # Authentification Kerberos aupres du domaine cible (#14) : un DC existant
        # est decouvert par son enregistrement SRV, puis le krb5.conf, le ticket et
        # la jonction le designent par son nom, comme l'exige Kerberos.
        join_dc=$(host -W 3 -t SRV "_ldap._tcp.dc._msdcs.${REALM,,}" "$DOMAIN_DNS" 2>/dev/null \
            | awk '/has SRV record/ {sub(/\.$/, "", $NF); print $NF; exit}')
        [[ -n $join_dc ]] || die "Aucun controleur du domaine ${REALM,,} n'est annonce par $DOMAIN_DNS."
        join_dc_ip=$(host -W 3 -t A "$join_dc" "$DOMAIN_DNS" 2>/dev/null \
            | awk '/has address/ {print $NF; exit}')
        [[ -n $join_dc_ip ]] || die "Adresse du controleur $join_dc introuvable via $DOMAIN_DNS."
        # Le nom du DC doit se resoudre localement, meme si son adresse figure deja
        # dans /etc/hosts sous un autre nom.
        grep -qiE "^[[:space:]]*[^#[:space:]]+([[:space:]]+[^[:space:]]+)*[[:space:]]+${join_dc//./\\.}([[:space:]]|$)" /etc/hosts || \
            printf '%s %s\n' "$join_dc_ip" "$join_dc" >>/etc/hosts
        install_content /etc/krb5.conf 0644 <<EOF
[libdefaults]
    default_realm = $REALM
    dns_lookup_kdc = false
    dns_lookup_realm = false

[realms]
    $REALM = {
        kdc = $join_dc
        admin_server = $join_dc
    }
EOF
        join_credentials=$(mktemp -d)
        join_user=$(kerberos_principal_of "$DOMAIN_ADMIN")
        KRB5CCNAME="FILE:$join_credentials/krb5cc" kinit "$join_user" <<<"$ADMIN_PASSWORD" >/dev/null || {
            rm -rf -- "$join_credentials"
            die "Authentification de $join_user refusee par le domaine $REALM (compte ou mot de passe)."
        }
        log "Authentification Kerberos de $join_user aupres de $join_dc reussie"
        # Le niveau fonctionnel est celui du domaine rejoint (#14, #16). Il est lu
        # sur le rootDSE du DC existant avant la jonction : a partir de 2012,
        # samba-tool refuse de manipuler le domaine tant que smb.conf ne declare
        # pas "ad dc functional level", qui doit donc etre ecrit par la jonction.
        joined_level=$(ldbsearch -H "ldap://$join_dc" -s base -b "" domainFunctionality 2>/dev/null \
            | awk '/^domainFunctionality:/ {print $2; exit}') || true
        case $joined_level in
            7) FUNCTION_LEVEL=2016 ;;
            6) FUNCTION_LEVEL=2012_R2 ;;
            5) FUNCTION_LEVEL=2012 ;;
            4) FUNCTION_LEVEL=2008_R2 ;;
            *)
                rm -rf -- "$join_credentials"
                die "Niveau fonctionnel du domaine $REALM illisible sur $join_dc (domainFunctionality: ${joined_level:-absent})."
                ;;
        esac
        log "Niveau fonctionnel du domaine rejoint : $FUNCTION_LEVEL (domainFunctionality $joined_level)"
        join_options=(--server="$join_dc" --use-kerberos=required
            --use-krb5-ccache="FILE:$join_credentials/krb5cc" --dns-backend=SAMBA_INTERNAL)
        [[ $FUNCTION_LEVEL == "2008_R2" ]] || \
            join_options+=(--option="ad dc functional level = $FUNCTION_LEVEL")
        join_status=0
        samba-tool domain join "$REALM" DC "${join_options[@]}" || join_status=$?
        KRB5CCNAME="FILE:$join_credentials/krb5cc" kdestroy >/dev/null 2>&1 || true
        rm -rf -- "$join_credentials"
        ((join_status == 0)) || die "La jonction au domaine $REALM a echoue (statut $join_status)."
        joined_domain=$(testparm -s --parameter-name='workgroup' 2>/dev/null | tr '[:lower:]' '[:upper:]')
        [[ -n $joined_domain ]] || die "Impossible de lire le domaine NetBIOS apres la jointure."
        DOMAIN=$joined_domain
    fi
fi

if ((ENABLE_PASSWORD_CHECK)); then
    hibp_python_value=False
    ((ENABLE_HIBP == 0)) || hibp_python_value=True
    install_content /usr/local/sbin/samba-password-check 0755 <<EOF
#!/usr/bin/python3
import hashlib
import sys
import urllib.error
import urllib.request

HIBP_ENABLED = $hibp_python_value
FORBIDDEN_TERMS = ("harden", "samba", "admin", "password")


def reject(message):
    print(message, file=sys.stderr)
    raise SystemExit(1)


password = sys.stdin.readline().rstrip("\r\n")
if len(password) < 15:
    reject("Le mot de passe doit contenir au moins 15 caracteres.")
if not all((any(char.isupper() for char in password),
            any(char.islower() for char in password),
            any(char.isdigit() for char in password),
            any(not char.isalnum() for char in password))):
    reject("Le mot de passe doit contenir majuscule, minuscule, chiffre et symbole.")
if any(term in password.casefold() for term in FORBIDDEN_TERMS):
    reject("Le mot de passe contient un terme interdit.")

if HIBP_ENABLED:
    digest = hashlib.sha1(password.encode("utf-8"), usedforsecurity=False).hexdigest().upper()
    request = urllib.request.Request(
        "https://api.pwnedpasswords.com/range/" + digest[:5],
        headers={"Add-Padding": "true", "User-Agent": "HardenBox-Samba-Password-Check"},
    )
    try:
        with urllib.request.urlopen(request, timeout=10) as response:
            compromised = any(
                line.partition(":")[0] == digest[5:]
                for line in response.read().decode("ascii").splitlines()
            )
    except (OSError, urllib.error.URLError):
        reject("Verification HIBP indisponible; changement refuse par securite.")
    if compromised:
        reject("Ce mot de passe figure dans une fuite de donnees connue.")
EOF
fi

if ((ENABLE_TRUSTED_LDAPS)); then
    install -o root -g root -m 0600 "$TLS_KEY_SOURCE" /var/lib/samba/private/tls/key.pem
    install -o root -g root -m 0644 "$TLS_CERT_SOURCE" /var/lib/samba/private/tls/cert.pem
    install -o root -g root -m 0644 "$TLS_CA_SOURCE" /var/lib/samba/private/tls/ca.pem
fi

# smb.conf est entierement produit par le modele du paquet, que SambaADPromo affiche
# avant l'installation. En reprise, le niveau fonctionnel deja declare est conserve.
if ((RESUME)); then
    FUNCTION_LEVEL=$(testparm -s --parameter-name='ad dc functional level' 2>/dev/null || true)
    FUNCTION_LEVEL=${FUNCTION_LEVEL:-2008_R2}
fi
smb_conf_options=()
[[ $FUNCTION_LEVEL == "2008_R2" ]] || smb_conf_options+=(functional-level)
((ENABLE_PASSWORD_CHECK == 0)) || smb_conf_options+=(password)
((ENABLE_SMB_HARDENING == 0)) || smb_conf_options+=(smb)
((ENABLE_WINBIND == 0)) || smb_conf_options+=(winbind)
((ENABLE_TRUSTED_LDAPS == 0)) || smb_conf_options+=(ldaps)
((ENABLE_AUDIT == 0)) || smb_conf_options+=(audit)
# Port de sshd sur ce DC, que samba-idmap-sync utilise pour joindre les autres DC
# (deploy-debian13.sh --ssh-port peut l'avoir change ; tous les DC ont le meme).
# sshd -T exige /run/sshd, absent dans l'environnement de l'installateur.
install -d -o root -g root -m 0755 /run/sshd
SSH_PORT=$(sshd -T 2>/dev/null | awk '$1 == "port" { print $2; exit }' || true)
if ! [[ $SSH_PORT =~ ^[0-9]+$ ]]; then
    log "Port de sshd illisible (sshd -T) : idmap sync:ssh port = 22"
    SSH_PORT=22
fi
log "Ecriture de /etc/samba/smb.conf depuis le modele HardenBox (${smb_conf_options[*]:-aucune option})"
smb_conf_new=$(mktemp)
/usr/lib/hardenbox/render-smb-conf \
    --set NETBIOS_NAME="${DC_HOSTNAME^^}" \
    --set REALM="$REALM" \
    --set REALM_LOWER="${REALM,,}" \
    --set WORKGROUP="$DOMAIN" \
    --set DNS_FORWARDER="$DNS_FORWARDER" \
    --set FUNCTION_LEVEL="$FUNCTION_LEVEL" \
    --set SSH_PORT="$SSH_PORT" \
    --enable "$(IFS=,; printf '%s' "${smb_conf_options[*]}")" \
    --output "$smb_conf_new"
testparm -s "$smb_conf_new" >/dev/null 2>&1 || {
    rm -f -- "$smb_conf_new"
    die "Le smb.conf produit par le modele est refuse par testparm."
}
install -o root -g root -m 0644 "$smb_conf_new" /etc/samba/smb.conf
rm -f -- "$smb_conf_new"

log "Configuration de Kerberos et du DNS local"
install_content /etc/krb5.conf 0644 <<EOF
[libdefaults]
    default_realm = $REALM
    dns_lookup_kdc = true
    dns_lookup_realm = false
EOF
rm -f /var/lib/samba/private/krb5.conf
install -o root -g root -m 0644 /etc/krb5.conf /var/lib/samba/private/krb5.conf

if systemctl list-unit-files systemd-resolved.service >/dev/null 2>&1; then
    systemctl disable --now systemd-resolved.service || true
fi
install_content /etc/NetworkManager/conf.d/91-samba-ad-dns.conf 0644 <<'EOF'
[main]
dns=none
EOF
if command -v nmcli >/dev/null 2>&1 && systemctl is-active --quiet NetworkManager; then
    nmcli general reload
fi
rm -f /etc/resolv.conf
{
    printf 'search %s\n' "${REALM,,}"
    printf 'nameserver %s\n' "${dns_servers[@]}"
} | install_content /etc/resolv.conf 0644

log "Demarrage du controleur de domaine"
systemctl unmask samba samba-ad-dc
systemctl enable samba-ad-dc
if [[ ${HARDENBOX_INSTALLER:-0} != 1 ]]; then
    systemctl daemon-reload
    systemctl start samba-ad-dc
fi

log "Configuration de Chrony pour le temps signe Active Directory"
grep -qF 'ntpsigndsocket /var/lib/samba/ntp_signd' /etc/chrony/chrony.conf || \
    printf '\nallow\nntpsigndsocket /var/lib/samba/ntp_signd\n' >>/etc/chrony/chrony.conf
chown root:_chrony /var/lib/samba/ntp_signd
chmod 0750 /var/lib/samba/ntp_signd
systemctl enable chrony
if [[ ${HARDENBOX_INSTALLER:-0} != 1 ]]; then
    systemctl restart chrony
fi

log "Ajout des regles nftables Samba AD"
if [[ -x /usr/sbin/secop-harden && -f /etc/secop/hardening.conf ]]; then
    sed -i 's/^SECOP_ROLE=.*/SECOP_ROLE="samba-ad-dc"/' /etc/secop/hardening.conf
    # Le profil Samba de secop n'ouvre pas AD Web Services (#14).
    secop_add_tcp_port 9389
    if [[ ${HARDENBOX_INSTALLER:-0} != 1 ]]; then
        (umask 022; /usr/sbin/secop-harden apply) || \
            log "AVERTISSEMENT: secop-harden apply a echoue; relancez: secop-harden apply"
    fi
elif [[ ${HARDENBOX_INSTALLER:-0} == 1 ]]; then
    log "Regles nftables conservees pour application au premier demarrage."
elif command -v nft >/dev/null 2>&1 && nft list chain inet filter input >/dev/null 2>&1; then
    if ! nft -a list chain inet filter input | grep -q 'hardenbox-samba-ad-tcp'; then
        nft insert rule inet filter input tcp dport \
            '{ 53, 88, 135, 139, 389, 445, 464, 636, 3268, 3269, 9389, 49152-65535 }' \
            ct state new accept comment 'hardenbox-samba-ad-tcp'
        nft insert rule inet filter input udp dport \
            '{ 53, 88, 123, 137, 138, 389, 464 }' \
            accept comment 'hardenbox-samba-ad-udp'
        ruleset_file=$(mktemp)
        printf 'flush ruleset\n\n' >"$ruleset_file"
        nft list ruleset >>"$ruleset_file"
        install -o root -g root -m 0644 "$ruleset_file" /etc/nftables.conf
        rm -f "$ruleset_file"
    fi
    nft --check --file /etc/nftables.conf
else
    log "AVERTISSEMENT: chaine nftables 'inet filter input' absente; configurez le pare-feu manuellement."
fi

log "Application de la politique de mot de passe"
if [[ $DEPLOYMENT == "forest" ]]; then
    samba-tool domain passwordsettings set \
        --complexity=on --history-length=24 --min-pwd-length=14 --max-pwd-age=360
fi

log "Validation de Samba AD, DNS, Kerberos et SYSVOL"
testparm --suppress-prompt >/dev/null
if [[ ${HARDENBOX_INSTALLER:-0} != 1 ]]; then
    systemctl is-active --quiet samba-ad-dc
    wait_until 90 samba-tool domain info 127.0.0.1
    wait_until 30 host -t A "$FQDN" 127.0.0.1
    wait_until 30 host -t SRV "_ldap._tcp.${REALM,,}" 127.0.0.1
    wait_until 30 host -t SRV "_kerberos._udp.${REALM,,}" 127.0.0.1
    CREDENTIAL_DIR=$(mktemp -d)
    credential_cache="$CREDENTIAL_DIR/krb5cc"
    kerberos_cache="FILE:$credential_cache"
    kerberos_principal=$(kerberos_principal_of "$DOMAIN_ADMIN")
    KRB5CCNAME="$kerberos_cache" kinit "$kerberos_principal" <<<"$ADMIN_PASSWORD"
    KRB5CCNAME="$kerberos_cache" klist
    KRB5CCNAME="$kerberos_cache" smbclient -L "$FQDN" --use-kerberos=required </dev/null \
        | grep -Eq 'sysvol|netlogon'
fi

log "Installation de Samba ADWS"
# Paquet samba-adws de la release du depot HardenSamba, copie par l'installateur.
adws_package=/var/cache/hardenbox/packages/samba-adws.deb
[[ -r $adws_package ]] || die "Paquet samba-adws absent: $adws_package"
# apt-get --no-download refuse les .deb locaux; les dependances sont deja installees.
dpkg -i "$adws_package"
dpkg-query -W -f='${Status}' samba-adws 2>/dev/null | grep -q 'install ok installed' || \
    die "samba-adws n'est pas installe."
# Le paquet laisse le service desactive et n'enregistre pas le SPN que demandent les
# outils Windows (host/<fqdn> sur le compte machine) : la promotion s'en charge.
adws_account="${DC_HOSTNAME^^}\$"
adws_spn="host/$FQDN"
if ! samba-tool spn list "$adws_account" 2>/dev/null | grep -qiF "$adws_spn"; then
    log "Enregistrement du SPN $adws_spn sur $adws_account"
    samba-tool spn add "$adws_spn" "$adws_account"
fi
systemctl enable samba-adws.service
if [[ ${HARDENBOX_INSTALLER:-0} != 1 ]]; then
    systemctl daemon-reload
    systemctl restart samba-adws.service
    wait_until 30 systemctl is-active --quiet samba-adws.service
    wait_until 30 sh -c "ss -ltn | grep -qE '[:.]9389[[:space:]]'"
fi

# samba-idmap-sync aligne idmap.ldb sur le PDC Emulator. Son paquet laisse ses unites
# desactivees (contrat des modules, regle 4.2) : la promotion les active sur chaque DC.
# Le service demarre ensuite avec samba-ad-dc ; le socket sert les autres DC. Tant que
# le paquet n'est pas installe, l'etape est sautee.
if systemctl list-unit-files samba-idmap-sync.service >/dev/null 2>&1; then
    log "Activation de la synchronisation d'idmap.ldb (samba-idmap-sync)"
    systemctl enable samba-idmap-sync.service samba-idmap-sync-serve.socket
    if [[ ${HARDENBOX_INSTALLER:-0} != 1 ]]; then
        systemctl daemon-reload
        systemctl start samba-idmap-sync-serve.socket samba-idmap-sync.service
    fi
else
    log "samba-idmap-sync n'est pas installe : synchronisation d'idmap.ldb non activee."
fi

if ((ENABLE_ONLINE_BACKUP)) && [[ ${HARDENBOX_INSTALLER:-0} != 1 ]]; then
    log "Creation d'une sauvegarde locale coherente de l'annuaire"
    ad_backup_dir="/var/backups/samba-ad"
    install -d -o root -g root -m 0700 "$ad_backup_dir"
    samba-tool domain backup offline --targetdir="$ad_backup_dir"
fi
if ((ENABLE_EXCHANGE_SCHEMA)); then
    log "Extension du schema Active Directory pour Exchange"
    /usr/sbin/exchange-schema-upgrade --src-dir "$EXCHANGE_LDF_DIR" --yes
fi
if ((RESUME)) || [[ $DEPLOYMENT == "forest" ]]; then
    log "Correction des GPO par defaut avec samba-dcgpofix"
    /usr/sbin/samba-dcgpofix --target both --profile windows --yes
fi
KRB5CCNAME="$kerberos_cache" kdestroy
rm -rf -- "$CREDENTIAL_DIR"
CREDENTIAL_DIR=""
ADMIN_PASSWORD=""
unset SAMBA_ADMIN_PASSWORD

log "Provisionnement termine avec succes."
log "Sauvegarde des fichiers d'origine: $BACKUP_DIR"
((ENABLE_ONLINE_BACKUP == 0)) || log "Sauvegarde en ligne de l'annuaire: $ad_backup_dir"
log "Configurez maintenant les clients avec $SERVER_IP comme serveur DNS, puis testez \\\\${REALM,,}\\sysvol."
install -d -o root -g root -m 0700 /var/lib/hardenbox
touch /var/lib/hardenbox/hb-sambaad.completed
rm -f -- /var/lib/hardenbox/sambaad-web.token
systemctl disable hb-sambaad-bootstrap.service hb-sambaad-setup-web.service || true