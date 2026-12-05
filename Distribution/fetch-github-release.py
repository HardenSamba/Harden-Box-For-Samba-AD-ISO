#!/usr/bin/env python3
"""Telecharge le paquet Debian de la derniere release GitHub d'un depot.

La derniere release stable (ni brouillon ni preversion) est interrogee par l'API
GitHub. Le fichier dont le nom correspond au motif est verifie avec l'empreinte
SHA-256 publiee par GitHub, conserve dans le cache, puis copie dans le dossier de
sortie.

Sans acces a GitHub, le dernier fichier deja verifie du cache est reutilise.
"""

import argparse
import hashlib
import json
import os
import re
import shutil
import sys
import urllib.request
from pathlib import Path

API = "https://api.github.com"


def fetch(url, accept="application/vnd.github+json"):
    headers = {"User-Agent": "HardenBox-build", "Accept": accept}
    token = os.environ.get("GITHUB_TOKEN")
    # Le jeton n'est envoye qu'a l'API : les fichiers sont servis par un autre hote.
    if token and url.startswith(API):
        headers["Authorization"] = f"Bearer {token}"
    request = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(request, timeout=120) as response:
        return response.read()


def sha256(path):
    hasher = hashlib.sha256()
    with open(path, "rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            hasher.update(block)
    return hasher.hexdigest()


def latest_asset(repository, pattern):
    """Retourne (tag, nom, url, empreinte sha256) du fichier de la derniere release."""
    release = json.loads(fetch(f"{API}/repos/{repository}/releases/latest"))
    assets = [asset for asset in release.get("assets", []) if pattern.fullmatch(asset["name"])]
    if len(assets) != 1:
        names = ", ".join(asset["name"] for asset in release.get("assets", [])) or "aucun"
        raise SystemExit(
            f"ERREUR: {repository} {release.get('tag_name')} : un fichier {pattern.pattern} attendu, "
            f"fichiers publies : {names}."
        )
    asset = assets[0]
    algorithm, _separator, checksum = (asset.get("digest") or "").partition(":")
    if algorithm != "sha256" or not re.fullmatch(r"[0-9a-f]{64}", checksum):
        raise SystemExit(f"ERREUR: empreinte SHA-256 absente pour {asset['name']} ({repository}).")
    return release["tag_name"], asset["name"], asset["browser_download_url"], checksum


def cached(cache_dir, pattern):
    """Dernier fichier du cache dont l'empreinte enregistree est toujours valide."""
    candidates = []
    for path in cache_dir.iterdir() if cache_dir.is_dir() else ():
        checksum_file = path.with_name(path.name + ".sha256")
        if pattern.fullmatch(path.name) and checksum_file.is_file():
            if checksum_file.read_text().split()[0] == sha256(path):
                candidates.append(path)
    return max(candidates, key=lambda path: path.stat().st_mtime, default=None)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("repository", help="depot GitHub, par exemple HardenSamba/Harden-Box-For-Samba-AD-ADWS")
    parser.add_argument("--asset", required=True, help="expression reguliere du nom du fichier a recuperer")
    parser.add_argument("--cache-dir", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    arguments = parser.parse_args()
    pattern = re.compile(arguments.asset)
    arguments.cache_dir.mkdir(parents=True, exist_ok=True)
    arguments.output_dir.mkdir(parents=True, exist_ok=True)

    try:
        tag, name, url, checksum = latest_asset(arguments.repository, pattern)
    except OSError as error:
        package = cached(arguments.cache_dir, pattern)
        if package is None:
            raise SystemExit(f"ERREUR: {arguments.repository} injoignable ({error}) et aucun paquet en cache.")
        print(f"AVERTISSEMENT: {arguments.repository} injoignable ({error}) : {package.name} du cache reutilise.",
              file=sys.stderr)
    else:
        package = arguments.cache_dir / name
        if not package.is_file() or sha256(package) != checksum:
            partial = package.with_name(package.name + ".partial")
            partial.write_bytes(fetch(url, accept="application/octet-stream"))
            if sha256(partial) != checksum:
                partial.unlink()
                raise SystemExit(f"ERREUR: empreinte SHA-256 differente pour {name} ({arguments.repository} {tag}).")
            partial.replace(package)
        package.with_name(package.name + ".sha256").write_text(f"{checksum}  {name}\n")
        print(f"{arguments.repository} {tag} : {name} verifie (sha256 {checksum[:12]}...)")
    shutil.copy2(package, arguments.output_dir / package.name)
    return 0


if __name__ == "__main__":
    sys.exit(main())
