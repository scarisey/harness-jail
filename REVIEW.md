# Revue du projet `harness-jail`

**Périmètre :** HEAD `96cd0c6` (`feat: template and dev shell`), avec `flake.lock` modifié localement et les anciens fichiers `REVIEW*.md` supprimés dans l'arbre de travail. Revue statique de l'ensemble du dépôt : module devenv, sandbox Bubblewrap, filtre réseau, package Copilot, checks, devShells, exemples, template Copier, CI et documentation. Aucun check n'a été compilé ni exécuté pendant cette revue.

**Verdict global :** l'architecture est saine et cohérente. Le sandbox est minimal par défaut, le filtre réseau repose sur une vraie frontière (socket Unix + tinyproxy dans le namespace hôte), la précédence des variables d'environnement est bien pensée et la documentation est très complète. Les principaux problèmes restants sont toutefois des écarts entre le template et la documentation, un exemple qui ne démarre pas tel quel, une fuite potentielle de secrets via `/etc/nix/nix.conf`, un risque de contournement indirect via des fichiers du projet exécutés sur l'hôte, des locks d'exemples obsolètes et une couverture de tests purement statique.

## Points forts

- Valeurs par défaut *fail-closed* : réseau coupé, environnement effacé, home hôte invisible, `/tmp` jetable, CAPs supprimées.
- Le filtre réseau ne laisse aucune route directe et force les variables `*_PROXY` après `environment` et `environmentFile`.
- Validation stricte des patterns et des entrées `NO_PROXY`, avec refus explicite d'une liste `connectPorts` vide.
- Maskage de `environmentFile` et séparation nette entre l'environnement construit dans le wrapper et celui transmis par Bubblewrap.
- Processus hôte (`tinyproxy`, `socat`) lancés avec un environnement minimal et nettoyés par groupe de processus.
- Documentation très détaillée des compromis (loopback, DNS rebinding, proxy local sur hôte partagé, accès au démon Nix).
- Code Nix lisible et formaté, commentaires utiles aux endroits critiques.

---

## Problèmes élevés

### 1. Le montage en écriture de la racine du projet permet une exécution de code hors sandbox à la prochaine invocation

`nix/modules/harness/devenv.nix` monte automatiquement `config.devenv.root` en lecture-écriture. C'est voulu pour que l'agent édite le projet, mais l'agent peut aussi modifier des fichiers que l'utilisateur exécutera ensuite **sur l'hôte**, hors sandbox :

- `devenv.nix`, `devenv.yaml`, `flake.nix`, `devenv.lock` : évaluation Nix puis exécution de scripts/hooks au prochain `devenv shell` ;
- `.git/hooks/*` ou configuration Git : exécution lors d'un commit/push de l'utilisateur ;
- scripts de build, `Makefile`, fichiers sourcés par le shell de l'utilisateur, etc.

Le même risque existe pour `environmentFile` s'il se trouve sous un chemin monté : le maskage empêche de le **lire**, mais pas l'agent de le modifier par un autre chemin équivalent si le fichier est aussi accessible ailleurs (copie, lien, autre vue du même répertoire).

Le README explique bien que le projet est monté en écriture et que le démon Nix est un privilège délibéré, mais il ne mentionne pas cette chaîne d'escalade indirecte. Elle est pourtant essentielle pour évaluer le modèle de menace, d'autant que l'exemple Copilot utilise `--yolo`.

**Recommandations :**

- Ajouter un avertissement clair dans la section sécurité et dans « How the sandbox works ».
- Envisager un mode « revue » où la racine du projet est montée en lecture seule, ou des exclusions configurables pour les fichiers sensibles (`.git/hooks`, `devenv.nix`, `flake.nix`).
- Rappeler d'inspecter `git diff` avant d'exécuter une commande hors sandbox (`devenv shell`, `git commit`, etc.).

### 2. `/etc/nix/nix.conf` est monté dans le sandbox et peut contenir des secrets hôtes

`nix/modules/harness/sandbox.nix` monte en lecture seule `/etc/nix/nix.conf`, `/etc/hosts`, `/etc/resolv.conf`, `/etc/nsswitch.conf` et `/etc/os-release`. Or `/etc/nix/nix.conf` contient couramment des directives sensibles comme `access-tokens = github.com=ghp_...`, voire des options de configuration globales. Le procédé contredit l'affirmation selon laquelle le sandbox n'a accès à aucun credential hôte.

De plus, `/etc/hosts` et `/etc/resolv.conf` exposent des informations sur le réseau de l'hôte même quand `enableNetwork = false`, ce que le README ne mentionne pas (il ne cite que `resolv.conf` et le bundle CA).

**Recommandations :**

- Ne pas monter `/etc/nix/nix.conf` par défaut, ou générer un fichier minimal (par exemple `experimental-features = nix-command flakes` et `sandbox = true`) à la place.
- Si le montage reste souhaité, le documenter explicitement comme pouvant exposer des jetons et proposer une option pour le désactiver.
- Documenter aussi `/etc/hosts`, `/etc/resolv.conf`, `/etc/nsswitch.conf` et `/etc/os-release` dans la liste des montages par défaut.

---

## Problèmes moyens

### 3. Le template Copier et le README ne correspondent pas

Le README (section « Copier template ») affirme :

- que le template demande « optional override for the `opencode` devenv input URL » ;
- que `devenv.yaml` contient les inputs devenv pour `harness-jail` **et `opencode`**.

En réalité :

- `templates/devenv-opencode/copier.yaml` ne pose qu'une question, `project_name` ;
- `templates/devenv-opencode/devenv.yaml.jinja` ne déclare que `nixpkgs` et `harness-jail`, sans input `opencode` ;
- `templates/devenv-opencode/devenv.nix.jinja` utilise directement `pkgs.opencode` depuis nixpkgs.

Le template généré semble fonctionnel, mais la documentation décrit un template différent (peut-être une version antérieure avec un flake `opencode`). Il faut aligner l'un sur l'autre : soit ajouter l'option `opencode_url` et l'input correspondant, soit simplifier le README pour refléter le template actuel.

### 4. L'exemple `devenv-copilot` échoue par défaut à cause de la licence unfree

`example/devenv-copilot/devenv.yaml` garde `# allow_unfree: true` commenté, alors que `devenv.nix` ajoute `pkgs.copilot` via l'overlay et le place dans `packages` et `services.harness-jail.package`. Le package Copilot est sous `unfreeRedistributable` (`nix/packages/copilot/default.nix`), donc une évaluation propre sans `NIXPKGS_ALLOW_UNFREE=1` échoue. Le README signale bien l'activation requise dans la section « Packages and overlay », mais l'exemple « complet » n'est pas directement exécutable.

**Recommandation :** décommenter `allow_unfree: true` dans l'exemple (ou documenter la variable d'environnement dans son README/commentaire).

### 5. Les `devenv.lock` des exemples sont obsolètes

Les locks commités ne correspondent plus aux manifestes :

- `example/devenv-opencode-simple/devenv.lock` contient encore un nœud racine `opencode` et `nixpkgs_3`, alors que l'input `opencode` a été supprimé de `devenv.yaml` ;
- les deux locks décrivent un `harness-flake` avec les anciens inputs `home-manager`, `pyproject-build-systems`, `pyproject-nix` et `uv2nix`, alors que le `flake.nix` actuel n'a plus que `nixpkgs`.

Même si devenv/Nix peut recalculer ou ignorer les entrées en trop, un lock versionné incohérent est trompeur et peut provoquer des comportements différents selon la version de l'outil ou le mode d'évaluation.

**Recommandation :** régénérer les deux locks après simplification du flake et les committer.

### 6. Les checks ne vérifient presque rien à l'exécution

`nix/checks.nix` ne contient que des tests statiques : comparaison du fichier de patterns, vérifications `grep` sur les scripts générés, tests de validation à l'évaluation. Aucun check ne lance réellement Bubblewrap, le relais `socat` ou `tinyproxy`. Les tests d'intégration NixOS présents dans l'historique avant la simplification du projet ont disparu.

Conséquences :

- une régression dans les arguments `bwrap` (ordre des binds, maskage, env, `--share-net`) ne serait pas détectée ;
- le README affirme que « les checks couvrent le comportement du filtre réseau », ce qui est exagéré : ils en vérifient seulement la sérialisation ;
- la précédence runtime de `HOME`, `PATH`, `environmentFile`, `environment` et des variables proxy n'est pas testée ;
- le nettoyage des processus hôtes et le comportement `CONNECT`/HTTPS ne sont pas testés.

**Recommandations :**

- Réintroduire un check d'intégration (VM NixOS ou test shell léger) qui démarre le wrapper avec `enableNetwork = true` et des patterns, vérifie un hôte autorisé, un hôte refusé, un accès direct impossible et le cas `NO_PROXY`.
- Tester au minimum la construction des arguments `bwrap` et la précédence des variables d'environnement via des hôtes factices.
- Reformuler le README tant que ces tests n'existent pas.

### 7. `environmentFile` est sourcé sans `HOME` ni `PATH` quand `clearEnv = true`

Le script interne est lancé via `env -i ... bash --noprofile --norc`, puis source `environmentFile` **avant** de passer `HOME`, `PATH` et les valeurs par défaut à Bubblewrap. Dans ce shell intermédiaire :

- `HOME` n'est pas défini (il n'est ajouté que plus tard via `--setenv HOME`);
- `PATH` n'est pas garanti ;
- toute interpolation comme `export FOO="$HOME/..."` ou `PATH="$PATH:..."` dans le fichier d'environnement s'évalue donc avec des valeurs vides ou inattendues, alors que le fichier est présenté comme un fichier shell standard.

**Recommandations :**

- Exporter `HOME="$sandbox_home"` (et éventuellement un `PATH` de base) dans le shell interne avant de sourcer le fichier, tout en permettant au fichier de redéfinir `HOME` pour le sandbox.
- Documenter explicitement que les variables de l'environnement hôte ne sont pas disponibles dans ce fichier lorsque `clearEnv = true`.

### 8. Port local `8888` codé en dur et adresse du proxy hôte sans retry

`nix/modules/harness/network-filter.nix` fixe `localPort = 8888` pour le relais dans le sandbox. Un service local de l'application (par exemple un serveur lancé par le harness) qui utilise déjà le port 8888 entre en conflit avec le relais, et deux instances dans des sandboxes différentes partagent le même port dans leur namespace respectif mais la même convention.

Côté hôte, l'adresse `127.x.y.z` est tirée aléatoirement avec `$RANDOM`, sans vérification de collision ni nouvel essai en cas d'échec de démarrage de tinyproxy. Le check de disponibilité échoue proprement, mais l'utilisateur doit relancer.

**Recommandations :**

- Rendre le port interne configurable (option `networkFilter.localPort`) ou le choisir dynamiquement en passant la valeur au relais et aux variables proxy.
- Ajouter une petite boucle de retry pour le choix de l'adresse/port hôte, ou laisser le système choisir un port libre.

### 9. Variable d'environnement cachée `HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS`

Le wrapper transmet et utilise `HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS`, une liste de chemins séparés par `:` montés en lecture-écriture dans le sandbox. Cette variable est utilisée par le devShell (`nix/devshells.nix`) pour monter le dépôt sans figer de chemin absolu dans le flake. Elle est documentée nulle part et permet à n'importe quel appelant du wrapper de monter des répertoires hôtes arbitraires en écriture.

Ce n'est pas une évasion depuis le sandbox (l'appelant est déjà l'utilisateur hôte), mais c'est une fonctionnalité implicite de la surface d'attaque du wrapper, et une variable d'environnement héritée par erreur par un processus qui lance `harness` changerait silencieusement les montages.

**Recommandations :**

- La documenter dans le README et dans la description des options.
- Ou générer le script du devShell directement avec le chemin du checkout plutôt que de passer par une variable d'environnement runtime.

---

## Points mineurs et remarques

- **`wait ...; exit $?` inutile sous `set -e`** : dans `nix/modules/harness/sandbox.nix` (mode proxy, lignes 198-199), `wait "$harness_pid"` non nul fait déjà sortir le script sous `set -e` ; le `exit $?` suivant est du code mort. Même remarque pour la fin du script de relais dans `network-filter.nix` si l'on veut préserver explicitement le code de retour. Utiliser `status=0; wait "$harness_pid" || status=$?; exit "$status"` si l'intention est de contrôler le message ou le statut.
- **Fallback de `XDG_RUNTIME_DIR`** : `network-filter.nix` teste `[ -d "$proxy_base" ]` mais pas la permission d'écriture ; si `XDG_RUNTIME_DIR` existe en lecture seule, `mktemp` échoue avec un message peu clair. Tester `[ -d ... ] && [ -w ... ]` avant de basculer sur `/tmp`.
- **`noProxy` validé même sans filtrage** : `validateNoProxyEntry` est appelé à chaque évaluation, y compris quand `patterns = []` et que le filtre est désactivé. Une valeur contenant une espace ou une virgule fait échouer l'évaluation alors qu'elle n'est pas utilisée. Valider uniquement si `enabled`, ou documenter ce comportement.
- **Commentaire Copilot fantôme** : dans `nix/packages/copilot/default.nix`, le commentaire indique « see the comment above dontAutoPatchelf » alors qu'aucun commentaire explicatif n'existe au-dessus de `dontAutoPatchelf = true`. Ajouter l'explication ou supprimer la référence.
- **Script de mise à jour** : `update.sh` utilise `nix hash to-sri` qui est déprécié dans les Nix récents (il fonctionne encore sur Nix 2.35 avec un avertissement). Migrer vers `nix hash convert --hash-algo sha256 --to sri`.
- **CI sur pull request** : `build.yml` exécute `nix flake check --no-build` sur les PR, donc les checks ne sont pas réellement exécutés avant fusion (seulement évalués). C'est probablement un choix de coût, mais cela laisse passer les régressions runtime ; envisager de lancer au moins les checks rapides sur PR.
- **Logs du proxy hôte** : `tinyproxy.log` est borné par `LogLevel Warning`, mais `bridge.log` reste non plafonné. Peu critique en usage normal, à garder en tête sur une session longue.
- **`ALL_PROXY` avec schéma HTTP** : la variable est positionnée à `http://127.0.0.1:8888`, ce qui convient à curl/aux clients HTTP mais peut surprendre les outils qui interprètent `ALL_PROXY` comme un proxy SOCKS. Le README pourrait le préciser.
- **Duplication des valeurs par défaut** : `nix/devshells.nix` réécrit manuellement une configuration `harnessCfg` (packages par défaut, args, etc.) qui duplique `nix/modules/harness/options.nix`. Une évolution des défauts du module risque de ne pas être reportée dans le devShell.
- **Exemples** : `example/devenv-opencode-simple/devenv.nix` ajoute `opencode` dans `packages` alors que le module le fournit déjà au sandbox ; c'est utile pour le shell externe mais redondant, à clarifier par un commentaire. Les exemples mélangent aussi import via `devenv.yaml` (`imports: - ../../nix/modules/harness`) et import par input flake recommandé dans le README ; harmoniser faciliterait la compréhension.

## Limitations connues (déjà identifiées, toujours présentes)

- La correspondance des patterns est **sensible à la casse** (`fnmatch`), documentée mais peu ergonomique : un client qui envoie `API.example.com` est refusé par un pattern `api.example.com`.
- Pas de prise en charge d'un proxy amont (`Upstream`) pour les réseaux d'entreprise.
- `tinyproxy` tourne sans directive `User`/`Group` explicite lorsque le wrapper est lancé en root.
- Aucun test runtime de la sémantique `fnmatch` (les checks ne vérifient que la sérialisation du fichier de patterns).
- Le proxy hôte reste accessible aux autres utilisateurs locaux sur l'hôte partagé (documenté dans le README, pas de correctif).
- Après un `SIGKILL`, des processus `tinyproxy`/`socat` et un répertoire `harness-jail-proxy.*` peuvent subsister (documenté dans le dépannage).

## Conclusion

Le projet atteint bien son objectif : un sandbox déclaratif, lisible et raisonnablement durci pour lancer des agents de codage avec un périmètre de fichiers et de réseau explicite. Les correctifs les plus utiles avant de considérer l'ensemble comme stable sont surtout :

1. clarifier et durcir le modèle de menace autour de la racine du projet en écriture et de `nix.conf` ;
2. corriger l'exemple Copilot (licence unfree) et les locks obsolètes ;
3. aligner le template Copier et le README ;
4. ajouter au moins un check d'intégration réellement exécuté ;
5. documenter ou corriger les aspérités du wrapper (`environmentFile` sans `HOME`, port 8888 fixe, variable de montage runtime).
