# Revue du projet `harness-jail`

**Périmètre :** arbre de travail sur HEAD `9bcaf65`, incluant les corrections #1, #2, #3, #6, #7 et #8 ainsi que les corrections locales #4 et #5. Revue mise à jour après exécution des checks statiques et du check d'intégration NixOS VM.

**Verdict global :** l'architecture est saine et cohérente. Le sandbox est minimal par défaut, le filtre réseau repose sur une vraie frontière (socket Unix + tinyproxy dans le namespace hôte), la précédence des variables d'environnement est bien pensée et la documentation est désormais alignée sur le comportement réel. Les principaux problèmes relevés lors de la revue précédente ont été corrigés et couverts par un test d'intégration NixOS VM. Il reste surtout #9 (variable de montage runtime non documentée), quelques points mineurs et les limitations connues ci-dessous.

## Points forts

- Valeurs par défaut *fail-closed* : réseau coupé, environnement effacé, home hôte invisible, `/tmp` jetable, CAPs supprimées.
- Le filtre réseau ne laisse aucune route directe et force les variables `*_PROXY` après `environment` et `environmentFile`, avec un port choisi dynamiquement.
- Validation stricte des patterns et des entrées `NO_PROXY`, avec refus explicite d'une liste `connectPorts` vide.
- Maskage de `environmentFile`, avec `HOME` et un `PATH` de base disponibles au sourcing lorsque `clearEnv = true`.
- Processus hôte (`tinyproxy`, `socat`) lancés avec un environnement minimal, nettoyés par groupe de processus, avec retry en cas de collision d'adresse/port.
- Documentation très détaillée des compromis (loopback, DNS rebinding, proxy local sur hôte partagé, accès au démon Nix, montages par défaut, risque d'exécution hors sandbox).
- Check d'intégration NixOS VM couvrant le filtre réseau, `NO_PROXY`, `CONNECT`, les variables d'environnement, le port dynamique, `mountNixConf` et le nettoyage.
- Code Nix lisible et formaté, commentaires utiles aux endroits critiques.

---

## Corrections vérifiées

- **#1 — Racine du projet en lecture-écriture :** `README.md` et le README du template Copier avertissent explicitement que l'agent peut modifier `devenv.nix`, les lockfiles, `.git/hooks`, scripts et `Makefile`, qui peuvent ensuite s'exécuter hors sandbox. Le README rappelle d'inspecter `git diff` avant `devenv shell`, `git commit` ou un build, et de garder les secrets hors des chemins inscriptibles.
- **#2 — `/etc/nix/nix.conf` :** il reste monté par défaut, mais l'option `services.harness-jail.mountNixConf = false` permet de l'omettre. Le README documente un tableau exhaustif des montages par défaut, notamment `/etc/nix/nix.conf` (risque d'`access-tokens`), `/etc/hosts`, `/etc/resolv.conf`, `/etc/nsswitch.conf` et `/etc/os-release`, exposés même sans réseau. L'affirmation « aucun credential hôte » a été corrigée.
- **#3 — Template Copier :** le README principal et le README généré indiquent que le template ne demande que `project_name`, que `devenv.yaml` ne déclare que `nixpkgs` et `harness-jail`, et que `opencode` vient de `pkgs.opencode` sans input dédié.
- **#4 — Exemple Copilot (correction locale) :** `example/devenv-copilot/devenv.yaml` active désormais `allow_unfree: true`.
- **#5 — Locks des exemples (correction locale) :** les `devenv.lock` de `devenv-copilot` et `devenv-opencode-simple` ont été régénérés et ne contiennent plus les anciens inputs supprimés ni le nœud `opencode` obsolète.
- **#6 — Tests runtime :** `nix/tests/integration.nix` ajoute un check `harness-jail-integration` basé sur `pkgs.testers.nixosTest`. Il vérifie les hôtes autorisés/refusés, la sensibilité à la casse, les ports `CONNECT`, l'absence d'accès direct, `NO_PROXY`, `environmentFile` avec `HOME`/`PATH`, la précédence de `environment`, le port proxy dynamique (avec un service local sur `8888`), `mountNixConf` et le nettoyage des processus hôtes. Les checks statiques ont été adaptés au nouveau découpage `noProxyEnv`/`proxyEnvNames`. Le check VM et les checks statiques ont été exécutés avec succès.
- **#7 — `environmentFile` avec `clearEnv = true` :** le script interne exporte `HOME="$sandbox_home"` et un `PATH` de base avant de sourcer le fichier. Le fichier peut les surcharger pour le sandbox, tandis que `environment` reste prioritaire. Le comportement et l'indisponibilité des variables hôtes sont documentés dans les options et le README.
- **#8 — Port dynamique et retry :** `localPort = 8888` a disparu. Le wrapper choisit à l'exécution un port haut non privilégié et une adresse `127.x.y.z`, avec une boucle de 10 tentatives en cas d'échec de démarrage/readiness. Le port est transmis au relais et utilisé pour construire les variables `*_PROXY`. Le fallback de `XDG_RUNTIME_DIR` vérifie aussi la permission d'écriture.

---

## Problème restant

### 9. Variable d'environnement cachée `HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS`

Le wrapper transmet et utilise `HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS`, une liste de chemins séparés par `:` montés en lecture-écriture dans le sandbox. Cette variable est utilisée par le devShell (`nix/devshells.nix`) pour monter le dépôt sans figer de chemin absolu dans le flake. Elle n'est toujours documentée ni dans le README ni dans les options, et permet à tout appelant du wrapper de monter des répertoires hôtes arbitraires en écriture.

Ce n'est pas une évasion depuis le sandbox (l'appelant est déjà l'utilisateur hôte), mais c'est une fonctionnalité implicite de la surface d'attaque du wrapper, et une variable d'environnement héritée par erreur par un processus qui lance `harness` changerait silencieusement les montages.

**Recommandations :**

- La documenter dans le README et dans la description des options.
- Ou générer le script du devShell directement avec le chemin du checkout plutôt que de passer par une variable d'environnement runtime.

---

## Points mineurs et remarques

- **`wait ...; exit $?` inutile sous `set -e`** : dans `nix/modules/harness/sandbox.nix` (mode proxy), `wait "$harness_pid"` non nul fait déjà sortir le script sous `set -e` ; le `exit $?` suivant est du code mort. Utiliser `status=0; wait "$harness_pid" || status=$?; exit "$status"` si l'intention est de contrôler le message ou le statut.
- **`noProxy` validé même sans filtrage** : `validateNoProxyEntry` est appelé à chaque évaluation, y compris quand `patterns = []` et que le filtre est désactivé. Une valeur contenant une espace ou une virgule fait échouer l'évaluation alors qu'elle n'est pas utilisée. Valider uniquement si `enabled`, ou documenter ce comportement.
- **Commentaire Copilot fantôme** : dans `nix/packages/copilot/default.nix`, le commentaire indique « see the comment above dontAutoPatchelf » alors qu'aucun commentaire explicatif n'existe au-dessus de `dontAutoPatchelf = true`. Ajouter l'explication ou supprimer la référence.
- **Script de mise à jour** : `update.sh` utilise `nix hash to-sri` qui est déprécié dans les Nix récents (il fonctionne encore sur Nix 2.35 avec un avertissement). Migrer vers `nix hash convert --hash-algo sha256 --to sri`.
- **CI sur pull request** : `build.yml` exécute `nix flake check --no-build` sur les PR, donc les checks — y compris le nouveau check VM — ne sont pas réellement exécutés avant fusion (seulement évalués). C'est probablement un choix de coût, mais cela laisse passer les régressions runtime ; envisager de lancer au moins les checks rapides sur PR.
- **Logs du proxy hôte** : `tinyproxy.log` est borné par `LogLevel Warning`, mais `bridge.log` reste non plafonné. Peu critique en usage normal, à garder en tête sur une session longue.
- **`ALL_PROXY` avec schéma HTTP** : la variable est positionnée à `http://127.0.0.1:<port dynamique>`, ce qui convient à curl/aux clients HTTP mais peut surprendre les outils qui interprètent `ALL_PROXY` comme un proxy SOCKS. Le README pourrait le préciser.
- **Duplication des valeurs par défaut** : `nix/devshells.nix` réécrit manuellement une configuration `harnessCfg` (packages par défaut, args, etc.) qui duplique `nix/modules/harness/options.nix`. Une évolution des défauts du module risque de ne pas être reportée dans le devShell.
- **Exemples** : `example/devenv-opencode-simple/devenv.nix` ajoute `opencode` dans `packages` alors que le module le fournit déjà au sandbox ; c'est utile pour le shell externe mais redondant, à clarifier par un commentaire. Les exemples mélangent aussi import via `devenv.yaml` (`imports: - ../../nix/modules/harness`) et import par input flake recommandé dans le README ; harmoniser faciliterait la compréhension.

## Limitations connues (déjà identifiées, toujours présentes)

- La correspondance des patterns est **sensible à la casse** (`fnmatch`), documentée mais peu ergonomique : un client qui envoie `API.example.com` est refusé par un pattern `api.example.com`. Le check VM couvre ce comportement et les globs simples, mais pas tous les cas fins de `fnmatch` (classes de caractères, point final, etc.).
- Pas de prise en charge d'un proxy amont (`Upstream`) pour les réseaux d'entreprise.
- `tinyproxy` tourne sans directive `User`/`Group` explicite lorsque le wrapper est lancé en root.
- Le proxy hôte reste accessible aux autres utilisateurs locaux sur l'hôte partagé (documenté dans le README, pas de correctif).
- Après un `SIGKILL`, des processus `tinyproxy`/`socat` et un répertoire `harness-jail-proxy.*` peuvent subsister (documenté dans le dépannage).

## Conclusion

Le projet atteint bien son objectif : un sandbox déclaratif, lisible et raisonnablement durci pour lancer des agents de codage avec un périmètre de fichiers et de réseau explicite. Les corrections #1 à #8 sont intégrées et le comportement runtime principal est désormais couvert par un check NixOS VM. Les points restants avant de considérer l'ensemble comme stabilisé sont surtout :

1. documenter ou supprimer la variable runtime `HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS` (#9) ;
2. exécuter réellement les checks rapides en CI sur les pull requests ;
3. traiter les points mineurs restants (logs du pont, duplication des défauts, validation `noProxy` sans filtrage).
