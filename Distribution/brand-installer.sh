#!/usr/bin/env bash

# Aux couleurs de Harden Box l'installateur graphique Debian (initrd gtk) :
# bandeau "HARDEN BOX" et palette violette du theme Plymouth a la place du bleu
# Debian. Les fichiers remplaces sont ajoutes dans une archive cpio concatenee
# a l'initrd d'origine : le noyau decompresse les archives a la suite et la
# derniere copie d'un fichier l'emporte, l'initrd Debian reste donc intact.
#
# Usage : brand-installer.sh INITRD_GTK_SOURCE INITRD_GTK_DESTINATION

set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
BANNER="$SCRIPT_DIR/personnalisation/installer/logo-hardenbox.png"
GTKRC=usr/share/themes/Clearlooks/gtk-2.0/gtkrc

source_initrd=${1:?Usage: brand-installer.sh INITRD_SOURCE INITRD_DESTINATION}
destination_initrd=${2:?Usage: brand-installer.sh INITRD_SOURCE INITRD_DESTINATION}
[[ -r $source_initrd ]] || { printf 'ERREUR: initrd introuvable : %s\n' "$source_initrd" >&2; exit 1; }
[[ -r $BANNER ]] || { printf 'ERREUR: bandeau introuvable : %s\n' "$BANNER" >&2; exit 1; }

overlay=$(mktemp -d)
trap 'rm -rf -- "$overlay"' EXIT

# Bandeau : memes noms et format (800x75) que ceux de Debian, themes clair et sombre.
install -d "$overlay/usr/share/graphics" "$overlay/${GTKRC%/*}"
for logo in logo_debian logo_debian_dark logo_installer logo_installer_dark; do
    install -m 0644 "$BANNER" "$overlay/usr/share/graphics/$logo.png"
done

# Theme GTK : le bleu Debian (selection, barre de progression) devient le violet du
# Plymouth et le beige un gris legerement violet. Le theme est lu dans l'initrd de la
# version de Debian construite, puis seules ses couleurs sont remplacees.
zcat -- "$source_initrd" | (cd "$overlay" && cpio -i --quiet --to-stdout "$GTKRC") >"$overlay/$GTKRC"
[[ -s $overlay/$GTKRC ]] || { printf 'ERREUR: %s absent de l initrd.\n' "$GTKRC" >&2; exit 1; }
declare -A colors=(
    ['#275e7e']='#6d28d9'  # selection, barre de progression (bleu Debian)
    ['#26475b']='#4c1d95'  # selection active
    ['#5f8ec4']='#8b5cf6'  # survol
    ['#bacedb']='#ddd6fe'  # barre de menu
    ['#ede9e3']='#efedf4'  # fond des fenetres
    ['#f9f7f3']='#f8f7fb'  # survol, menus
    ['#efebe5']='#f0eef5'  # zones inactives, onglets
    ['#dcd4c9']='#ddd8e8'  # elements actifs
    ['#e8e5de']='#e9e6ef'  # champs inactifs
    ['#f6f4f1']='#f6f5fa'  # boutons
    ['#f2efeb']='#f2f0f7'  # boutons inactifs
    ['#faf9f8']='#fbfafd'  # boutons survoles
    ['#b5b3ac']='#b3afbd'  # texte inactif
)
for debian_color in "${!colors[@]}"; do
    grep -qi -- "\"$debian_color\"" "$overlay/$GTKRC" || \
        printf 'AVERTISSEMENT: couleur %s absente du theme de l installateur.\n' "$debian_color" >&2
    sed -i "s/\"$debian_color\"/\"${colors[$debian_color]}\"/Ig" "$overlay/$GTKRC"
done

archive=$(mktemp)
(cd "$overlay" && find usr -print | LC_ALL=C sort | cpio -o -H newc -R 0:0 --quiet) | gzip -9n >"$archive"
cat -- "$source_initrd" "$archive" >"$destination_initrd"
rm -f -- "$archive"
chmod 0644 "$destination_initrd"
printf 'Installateur aux couleurs Harden Box : %s\n' "$destination_initrd"
