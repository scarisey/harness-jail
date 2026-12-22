# Revue du projet `harness-jail`

**Périmètre :** arbre de travail sur HEAD `9bcaf65`, incluant les corrections #1 à #9, les points mineurs et la couverture CI des pull requests. Revue mise à jour après implémentation et exécution des checks statiques, du build des checks rapides et du check d'intégration NixOS VM.

**Verdict global :** l'architecture est saine et cohérente. Le sandbox est minimal par défaut, le filtre réseau repose sur une vraie frontière (socket Unix + tinyproxy dans le namespace hôte), la précédence des variables d'environnement est bien pensée et la documentation est désormais alignée sur le comportement réel. Tous les problèmes relevés lors de la revue précédente sont traités : #1 à #9 sont corrigés, les points mineurs sont corrigés ou documentés, et les PR exécutent désormais au moins les checks rapides. Seules les limitations connues ci-dessous restent, documentées.

**Décision pour #9 :** la variable `HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS` est conservée pour le devShell, mais uniquement derrière l'option interne `allowRuntimeReadWritePaths = true`. Les wrappers ordinaires l'ignorent et la suppriment de l'environnement ; son comportement est documenté dans le README et couvert par les checks statiques et VM.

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
- **#9 — Variable runtime `HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS` :** elle est désormais limitée aux wrappers construits avec `allowRuntimeReadWritePaths = true` (le devShell), qui passe `$PWD` explicitement sans l'exporter dans `shellHook`. Les wrappers devenv normaux ignorent la variable et la suppriment avant de lancer Bubblewrap, y compris avec `clearEnv = false`. Le script interne la consomme et la retire de l'environnement du sandbox. Documentée dans le README (chemins séparés par `:`, répertoires existants uniquement, frontière de confiance côté appelant) et couverte par un check statique et le check VM (montage accepté uniquement en opt-in, variable absente du sandbox).
- **Points mineurs :** le `exit $?` mort après `wait` est supprimé dans `sandbox.nix` ; `noProxy` n'est validé que lorsque le filtrage est activé (test ajouté) ; le commentaire Copilot au-dessus de `dontAutoPatchelf` est complété ; `update.sh` utilise `nix hash convert --hash-algo sha256 --to sri` ; les défauts partagés vivent dans `nix/modules/harness/defaults.nix` et sont consommés par `options.nix`, `devenv.nix` et `devshells.nix` ; les exemples importent le module via l'input flake et le package `opencode` redondant est expliqué ; le README précise que `ALL_PROXY` est une URL de proxy HTTP et que `bridge.log` n'est pas plafonné (limitation acceptée et documentée).
- **CI sur pull request :** le flake expose `harness-jail-fast-checks`, agrégat des checks statiques. `build.yml` évalue tous les checks (`--no-build`) et construit cet agrégat sur les PR ; la suite complète, y compris le check VM, reste exécutée sur les pushs vers `main` et les lancements manuels.

---

## Ancien problème #9 — historique et résolution

Le wrapper transmettait et utilisait `HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS`, une liste de chemins séparés par `:` montés en lecture-écriture dans le sandbox. Elle était utilisée par le devShell (`nix/devshells.nix`) pour monter le dépôt sans figer de chemin absolu dans le flake, sans être documentée, et tout appelant du wrapper pouvait monter des répertoires hôtes arbitraires en écriture.

Ce n'était pas une évasion depuis le sandbox (l'appelant est déjà l'utilisateur hôte), mais une fonctionnalité implicite de la surface d'attaque du wrapper, et une variable héritée par erreur changeait silencieusement les montages.

**Résolution appliquée :** opt-in strict dans `mkBwrapCommand`, suppression systématique de la variable avant le sandbox, devShell seul autorisé à la définir, documentation complète dans le README et tests statiques/VM. Les checks statiques, le build de `harness-jail-fast-checks`, le check VM et `nix fmt -- --check .` passent.

---

## Points mineurs et remarques — tous traités

- **`wait ...; exit $?` inutile sous `set -e` — corrigé :** le `exit $?` mort dans `nix/modules/harness/sandbox.nix` (mode proxy) est supprimé ; le commentaire précise que l'interruption de `wait` déclenche le trap `EXIT` de nettoyage.
- **`noProxy` validé même sans filtrage — corrigé :** `validateNoProxyEntry` n'est appliqué que lorsque le filtrage est activé (`enabled`). Un check vérifie qu'une entrée invalide est acceptée quand les patterns sont vides.
- **Commentaire Copilot fantôme — corrigé :** le commentaire au-dessus de `dontAutoPatchelf = true` explique désormais le format SEA et pourquoi seul l'interpréteur est patché.
- **Script de mise à jour — corrigé :** `update.sh` utilise `nix hash convert --hash-algo sha256 --to sri` (vérifié sur Nix 2.35).
- **CI sur pull request — corrigé :** les PR exécutent l'évaluation des checks et le build de `harness-jail-fast-checks` ; la suite complète avec la VM reste sur pushs `main` et lancements manuels.
- **Logs du proxy hôte — documenté :** `tinyproxy.log` ne journalise que les avertissements et erreurs réelles ; `bridge.log` reste non plafonné et cette limitation est maintenant documentée dans le dépannage.
- **`ALL_PROXY` avec schéma HTTP — documenté :** le README précise que les six variables utilisent une URL `http://127.0.0.1:<port>` et que les clients considérant `ALL_PROXY` uniquement comme un proxy SOCKS ne sont pas supportés.
- **Duplication des valeurs par défaut — corrigé :** les défauts partagés sont centralisés dans `nix/modules/harness/defaults.nix` et réutilisés par les options, le module devenv et le devShell ; l'injection `nix`/`devenv` et les variables `NIX_*` du module sont factorisées dans `withDevenvRuntime`.
- **Exemples — corrigés :** le package `opencode` redondant est expliqué comme outil du shell externe ; les deux exemples importent le module via l'input flake `harness-flake`, de façon homogène.

## Limitations connues (déjà identifiées, toujours présentes)

- La correspondance des patterns est **sensible à la casse** (`fnmatch`), documentée mais peu ergonomique : un client qui envoie `API.example.com` est refusé par un pattern `api.example.com`. Le check VM couvre ce comportement et les globs simples, mais pas tous les cas fins de `fnmatch` (classes de caractères, point final, etc.).
- Pas de prise en charge d'un proxy amont (`Upstream`) pour les réseaux d'entreprise.
- `tinyproxy` tourne sans directive `User`/`Group` explicite lorsque le wrapper est lancé en root.
- Le proxy hôte reste accessible aux autres utilisateurs locaux sur l'hôte partagé (documenté dans le README, pas de correctif).
- Après un `SIGKILL`, des processus `tinyproxy`/`socat` et un répertoire `harness-jail-proxy.*` peuvent subsister (documenté dans le dépannage).

## Conclusion

Le projet atteint bien son objectif : un sandbox déclaratif, lisible et raisonnablement durci pour lancer des agents de codage avec un périmètre de fichiers et de réseau explicite. Toutes les corrections #1 à #9, les points mineurs et la couverture CI PR sont intégrées et le comportement runtime principal est couvert par un check NixOS VM.

Vérifications exécutées après implémentation :

- `nix fmt -- --check .` ;
- `nix flake check --impure --accept-flake-config --no-build` ;
- build de `checks.x86_64-linux.harness-jail-fast-checks` ;
- build et exécution du check VM `checks.x86_64-linux.harness-jail-integration` ;
- conversion de hash de `update.sh` vérifiée avec `nix hash convert`.

Il ne reste que les limitations connues ci-dessus, toutes documentées.
