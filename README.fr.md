<p align="center"><img src="Resources/AppIcon.svg" width="128" alt="SUS Fetcher"></p>

<h1 align="center">SUS Fetcher</h1>

<p align="center">
  <b>Télécharge les installers macOS et les firmwares IPSW d'Apple, en un clic</b><br>
  App macOS native — Apple Silicon et Intel, macOS 14+, sans aucune dépendance
</p>

<p align="center">
  <a href="https://github.com/Matt-uSk/SUSFetcher/releases/latest"><img src="https://img.shields.io/github/v/release/Matt-uSk/SUSFetcher?label=Version&color=2ea44f" alt="Release"></a>
  <a href="https://github.com/Matt-uSk/SUSFetcher/releases"><img src="https://img.shields.io/github/downloads/Matt-uSk/SUSFetcher/total?label=T%C3%A9l%C3%A9chargements&color=0a84ff" alt="Downloads"></a>
  <a href="https://github.com/Matt-uSk/SUSFetcher/stargazers"><img src="https://img.shields.io/github/stars/Matt-uSk/SUSFetcher?label=%C3%89toiles&color=f5a623&logo=github&logoColor=white" alt="Stars"></a>
  <a href="#installation"><img src="https://img.shields.io/badge/macOS-14%2B-8e8e93?logo=apple&logoColor=white" alt="macOS 14+"></a>
  <a href="CHANGELOG.md"><img src="https://img.shields.io/badge/Historique-voir-6f42c1" alt="Changelog"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/Licence-MIT-0075ca" alt="MIT"></a>
  <a href="https://ko-fi.com/mattusk"><img src="https://img.shields.io/badge/Ko--fi-Offrir%20un%20caf%C3%A9-FF5E5B?logo=ko-fi&logoColor=white" alt="Ko-fi"></a>
</p>

<p align="center">🇬🇧 <a href="README.md">English version</a></p>

App macOS native (Swift/SwiftUI, Universal — Apple Silicon et Intel, macOS 14+, sans aucune dépendance) qui lit le catalogue Apple Software Update et télécharge `InstallAssistant.pkg` **en un clic**, sans passer par clic droit → Packages → InstallAssistant.pkg.

## Origine et crédits

- **Inspiré de [SUS Inspector](https://github.com/hjuutilainen/sus-inspector)** de Hannes Juutilainen. Le concept (parcourir le catalogue Apple Software Update et en extraire les paquets) vient de là. SUS Inspector reposant sur Python 2 / PyObjC, SUS Fetcher en est une réécriture complète et moderne, centrée sur le téléchargement des installers macOS. Aucun code de SUS Inspector n'a été repris.
- **La majorité du code a été écrite par [Claude](https://claude.ai) (Anthropic)**.
- Données de sécurité et de compatibilité : **[SOFA](https://sofa.macadmins.io)** de Mac Admins Open Source (Apache 2.0).
- Le passage en DFU des Mac Apple Silicon utilise **[macvdmtool](https://github.com/AsahiLinux/macvdmtool)** des contributeurs Asahi Linux (Apache 2.0, voir `ThirdParty/macvdmtool`).

## Fonctions

- Sidebar **Installers macOS** / **Autres** / **iPhone** / **iPad** / **Mac** / **Téléchargements** (⌘1 … ⌘6)
- Bouton « InstallAssistant.pkg » par ligne, double-clic, multi-sélection (clic droit)
- Page Téléchargements + mini-moniteur en bas de la sidebar : progression, vitesse, temps restant, **pause / reprise**, annulation, réessai
- Confirmation avant de quitter si des téléchargements sont en cours
- File d'attente avec un nombre de téléchargements simultanés configurable
- **Appareils connectés** : iPhone, iPad et tout appareil Apple en DFU / Recovery (Mac Apple Silicon compris) apparaissent en bas de la barre latérale, identifiés automatiquement, avec leurs firmwares et un statut « à jour / mise à jour disponible »
- **Mode DFU** : passer en DFU (ou redémarrer) un Mac Apple Silicon ou un iPad USB-C relié à ce Mac en un clic, sans combinaison de touches ; guides pas à pas pour iPhone / iPad
- **Sur ce Mac** : les fichiers déjà téléchargés, identifiés (même renommés), avec un badge « version plus récente disponible »
- Détection des fichiers déjà présents dans le dossier de destination (**✓ Présent**), même renommés (taille + empreinte), pour éviter de les retélécharger
- Produits « Autres » : menu des paquets, rangés dans `<Titre> <version> [<Product ID>]/`
- Canaux : Public, Bêta publique, Bêta développeur, AppleSeed — produits bêta marqués BÊTA, filtre « Bêtas uniquement »
- Recherche par titre / version / build / Product ID
- **Collections** : tes propres sections dans la sidebar, renommables et réordonnables, pour regrouper des versions de macOS (ex. « macOS Tahoe », toujours à jour) et des modèles d'iPhone / iPad / Mac — avec **Télécharger les dernières versions…** et un récapitulatif (taille, espace disque) avant de lancer
- **Firmwares (IPSW)** iPhone, iPad et Mac Apple Silicon, basés sur [ipsw.me](https://ipsw.me) : liste des modèles, versions avec statut de signature Apple, filtre « Signés uniquement », téléchargement en un clic dans `IPSW/` avec **vérification d'empreinte automatique**. Si ipsw.me ne répond pas, l'app utilise sa dernière copie enregistrée, puis les listes de restauration officielles d'Apple (dernière version signée)
- Métadonnées (.dist) mises en cache dans `~/Library/Application Support/SUSFetcher/`

## Réglages (⌘,)

- **Langue** : système / français / English (changement immédiat)
- **Apparence** : système / clair / sombre
- **Dossier de téléchargement** par défaut
- **Catalogue Apple** : version de macOS détectée, URL de catalogue personnalisée (optionnelle)
- **Nommage des installers** et **des IPSW** : préréglages ou modèle personnalisé, avec aperçu
- **Téléchargements simultanés** : de 1 à 10, les autres attendent dans une file
- **Synchronisation automatique** : par collection, à la fréquence choisie, avec suppression optionnelle (à la Corbeille) des anciennes versions qu'elle a téléchargées

| Préréglage | Exemple |
|---|---|
| Nom Apple d'origine | `macOS Tahoe 26.7.1 (25H123)/InstallAssistant.pkg` |
| InstallAssistant + version + build | `InstallAssistant-26.7.1-25H123.pkg` |
| Lisible (défaut) | `InstallermacOSTahoe-26.7.1.pkg` |
| Lisible + build | `InstallermacOSTahoe-26.7.1-25H123.pkg` |

Jetons du modèle personnalisé : `{name}` (titre sans espaces), `{title}`, `{version}`, `{build}`, `{id}`.
Un jeton vide est supprimé avec son séparateur. Si le nom ne contient ni version, ni build, ni ID, chaque version va dans son propre sous-dossier : les installers ne se remplacent jamais.

## Installation

Télécharger la dernière version dans les [Releases](https://github.com/Matt-uSk/SUSFetcher/releases), décompresser et glisser **SUS Fetcher.app** dans `/Applications`.

L'app est signée ad-hoc (pas de Developer ID Apple) : au premier lancement macOS la bloque. Retirer la quarantaine une fois :

```bash
xattr -dr com.apple.quarantine "/Applications/SUS Fetcher.app"
```

App Universal (Apple Silicon et Intel), macOS 14 ou plus récent.

Ensuite, SUS Fetcher **se met à jour tout seul** : il consulte les Releases GitHub une fois par jour (ou *SUS Fetcher → Rechercher les mises à jour…*) et peut installer la nouvelle version et se relancer en un clic.

## Build depuis les sources

```bash
chmod +x build-app.sh
./build-app.sh 1.0.0      # → build/SUS Fetcher.app (Universal)
ARCHS=arm64 ./build-app.sh 1.0.0   # Apple Silicon seul, plus rapide
```

Ou pour tester rapidement : `swift run`. Ou `open Package.swift` pour l'ouvrir dans Xcode.

## Versions futures de macOS

Rien à modifier ni à recompiler. Au lancement, SUS Fetcher détecte la dernière version majeure publiée par Apple : il part de la plus haute version connue (version du Mac, dernière détection, ou 27) et teste les catalogues suivants jusqu'au premier 404. Le résultat est mémorisé, et visible dans la barre de statut et les réglages.

Le catalogue public contient de toute façon les nouveaux installers (Apple les ajoute aussi aux anciens catalogues) ; la détection sert surtout aux canaux bêta, dont l'URL inclut le numéro de version. En dépannage, une URL de catalogue personnalisée peut être saisie dans les réglages.

## Soutenir le projet

SUS Fetcher est gratuit et le restera. S'il te fait gagner du temps, tu peux m'offrir un café sur **[Ko-fi](https://ko-fi.com/mattusk)** ☕ — merci !

## Historique des versions

Voir [CHANGELOG.md](CHANGELOG.md) (en anglais).

## Licence

[MIT](LICENSE) — fais-en ce que tu veux. L'outil `macvdmtool` embarqué est sous Apache 2.0 (`ThirdParty/macvdmtool`).

