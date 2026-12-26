# Revue de la branche `feat/audit_log` — état courant

**Périmètre :** working tree courant, incluant la migration Squid et le refactoring en modules/scripts.  
**Date :** 2026-12-26  
**Vérifications exécutées :**

- `nix fmt -- --check .` ✅
- `nix build .#checks.x86_64-linux.harness-jail-fast-checks` ✅
- `nix build .#checks.x86_64-linux.harness-jail-integration` (VM NixOS) ✅

---

## Verdict

La branche est dans un très bon état. Les anciens points bloquants de la revue initiale — contournement par origin-form, fuite de query/fragment, décisions recalculées au lieu d'être corrélées, masquage runtime incomplet, rotation sans garanties, permissions et comportement fail-closed — sont traités par la migration vers Squid et le refactoring.

Le code est désormais mieux découpé et plus testable. Il reste quelques défauts moyens (substitution de template, processus orphelins) et des trous de couverture à combler avant fusion.

---

## Points forts

- **Décisions d'audit prises par Squid** via annotations ACL (`decision`, `reason`, `scheme`), sans recalcul ni corrélation de logs côté helper.
- **Suppression du helper Python** et du FIFO : Squid écrit directement le JSON Lines, ce qui élimine les risques de divergence décision/journal.
- **Modules purs et testables** :
  - `network-filter/patterns.nix` : validation et traduction `fnmatch` → regex ;
  - `network-filter/config.nix` : résolution/validation en un enregistrement immuable ;
  - `network-filter/paths.nix` : normalisation et containment de chemins ;
  - `network-filter/mounts.nix` : modèle de montages et dérivation des racines visibles ;
  - `network-filter/squid-config.nix` : ACL et règles `http_access` pilotées par des données + renderer pur.
- **Golden test** de la configuration Squid, tests purs patterns/paths/mounts et `shellcheck` sur les scripts générés.
- **Scripts shell extraits** dans `nix/modules/harness/scripts/` avec templates explicites et validés.
- **`proxy-host` à sous-commandes** (`preflight`, `start`, `rotate`, `stop`, `pid`, `status`) avec état dans un répertoire dédié.
- **Masquage statique et runtime unifiés** : `logMaskPaths` est dérivé des montages et de `paths.nix`, et le masquage runtime est calculé dans le script inner.
- **Comportement préservé** : la suite d'intégration VM passe avec les mêmes scénarios fonctionnels.

---

## Problèmes à corriger

### 1. Substitution globale du template Squid fragile — **moyen**

**Fichiers concernés :**

- `nix/modules/harness/scripts/proxy-host.sh:158-161`
- `nix/modules/harness/network-filter/squid-config.nix`

`proxy-host start` remplace les tokens `@PROXY_DIR@`, `@PROXY_ADDR@` et `@PROXY_PORT@` dans **tout le contenu** du template de configuration Squid.

Deux problèmes concrets :

1. **Bash `patsub_replacement`** est activé par défaut avec Bash 5.3 (version du wrapper Nix). Si `$state_dir` contient `&` (par exemple via `XDG_RUNTIME_DIR`), le remplacement `${template_content//@PROXY_DIR@/$state_dir}` insère le motif matché au lieu de la chaîne littérale. Vérifié :

   ```sh
   state='a&b'; x='x@PROXY_DIR@y'
   printf '%s\n' "${x//@PROXY_DIR@/$state}"
   # affiche : xa@PROXY_DIR@by
   ```

2. **Collision de tokens avec les chemins utilisateur.** La validation de `logFile` n'interdit que les whitespaces ; un chemin contenant `@PROXY_PORT@` ou `@PROXY_DIR@` est accepté. Le préflight et le masquage utilisent le chemin littéral, tandis que la substitution réécrit aussi le chemin dans la configuration Squid. Squid peut alors écrire dans un autre chemin que celui validé et masqué, ce qui casse l'invariant « tout journal visible est masqué ».

**Correction recommandée :**

- ne pas appliquer de substitution globale au template ;
- générer la configuration avec des lignes/arguments explicites ou remplacer uniquement les lignes d'en-tête concernées ;
- échapper `&` et `\` dans les valeurs de remplacement si la substitution Bash est conservée ;
- rejeter les tokens `@...@` dans `logFile` ;
- ajouter un test avec un chemin contenant `&` ou un token.

---

### 2. Processus Squid/socat orphelins et surveillance par polling — **moyen**

**Fichiers concernés :**

- `nix/modules/harness/scripts/proxy-host.sh:163-217` (`start`)
- `nix/modules/harness/sandbox.nix:315-331` (surveillance pendant la session)

`proxy-host start` lance Squid et `socat` en arrière-plan puis **quitte**. Les processus sont donc réparentés à PID 1. Le wrapper ne peut plus les `wait`, et la surveillance de Squid dans `sandbox.nix` se fait par une boucle `kill -0` toutes les 50 ms.

Conséquences :

- si PID 1 ne reap pas les zombies (conteneur/CI), `kill -0` peut continuer à réussir après la mort de Squid ;
- le code de sortie réel de Squid est perdu ;
- `proxy-host stop --graceful` ne peut que constater la disparition du PID et peut attendre jusqu'au timeout si le processus est zombie ;
- régression de robustesse par rapport à l'ancienne gestion où les processus de proxy étaient des enfants directs du wrapper.

Sur un hôte NixOS/systemd classique cela fonctionne (la VM d'intégration passe), mais il faut au minimum :

- détecter l'état zombie via `/proc/$pid/stat` (état `Z`) dans `kill -0` ou le monitoring ;
- ou conserver un superviseur parent qui garde Squid comme enfant et attend son statut ;
- ou documenter explicitement cette limite et sa portée.

---

### 3. Couverture de tests incomplète sur des invariants sensibles — **moyen**

La suite existante est solide, mais certains points de la spec restent non vérifiés :

- **Échec d'écriture/rotation Squid** (`on-error=die`) pendant une session : seul le `kill -KILL` de Squid est testé.
- **Tentative de démarrage échouée** (collision de port / échec de readiness) : le test ne vérifie pas explicitement qu'aucune entrée d'audit n'est écrite et qu'aucun processus ne reste.
- **`shellcheck` sur une seule fixture** : `nix/checks/shell.nix` ne vérifie que la variante logging + runtime activés (`clearEnv = true`, sans `environmentFile`). Les branches sans logging, `clearEnv = false`, `environmentFile`, `mountNixConf = false`, etc. ne sont pas passées à `shellcheck`.

**Correction recommandée :**

- ajouter un test VM d'échec d'écriture/rotation Squid ;
- ajouter un test VM de collision/retry de démarrage ;
- paramétrer `harness-jail-shell-syntax` sur plusieurs configurations représentatives (logging on/off, clearEnv on/off, envFile, runtime paths on/off).

---

### 4. Générations numériques non canoniques mal gérées — **mineur**

**Fichier concerné :** `nix/modules/harness/scripts/proxy-host.sh:78-100`

Le préflight accepte tout suffixe numérique, y compris avec zéros initiaux (`.00`, `.01`). Ces fichiers sont considérés comme des générations retenues et `chmod`és en `0600`, mais ne figurent pas dans `logPaths` (qui ne contient que `.0`…`.N-1`). S'ils se trouvent sous un répertoire monté dans la sandbox, ils ne sont donc pas masqués.

**Correction recommandée :** n'accepter que le nommage canonique Squid (`0` ou `[1-9][0-9]*`) pour les générations, et supprimer/rejeter les suffixes non canoniques.

---

### 5. Incohérences mineures et nettoyages — **mineur**

- `README.md` indique que les diagnostics Squid sont imprimés en cas d'échec de démarrage ou du proxy, mais un échec de `proxy-host rotate` quitte sans afficher `cache.log`/`squid.log`/`bridge.log`. Soit imprimer les logs dans ce cas, soit préciser la documentation.
- `nix/modules/harness/network-filter/config.nix` calcule `regexPatterns`, mais `network-filter.nix` rappelle `patternsLib.renderRegexFile resolved.patterns` et ignore ce champ. Le champ est donc redondant ou inutilisé.
- Imports/helpers inutilisés :
  - `optionalString` importé sans usage dans `config.nix` ;
  - `bindAll` inutilisé dans `sandbox.nix`.
- Les nouveaux fichiers sont actuellement en `git add -N` (intent-to-add) afin que le flake local les inclue. Penser à les `git add` réellement avant le commit, sinon un `git commit` sans ajout explicite pourrait les omettre.

---

## Tests et couverture

### Ce qui est couvert

- Tests purs `patterns`, `paths`, `mounts`.
- Golden test de la configuration Squid (logging activé).
- Checks statiques de configuration logging on/off, validation des options, motifs, masquage statique/runtime.
- `shellcheck` sur `proxy-host`, `proxy-relay` et une variante du script inner.
- VM : filtrage HTTP/allowed/denied, `CONNECT` et ports, journal JSONL, absence de secrets, rotation au démarrage, `logMaxFiles = 0`, permissions `0600`, masquage futur/runtime, échec de préflight, arrêt du harness en cas de mort de Squid, concurrence.

### Ce qui manque encore

- Test d'échec d'écriture/rotation Squid.
- Test de retry après échec de démarrage.
- `shellcheck` sur toutes les variantes du script inner.
- Test de chemin `logFile` contenant un token `@...@` ou un caractère `&`.

---

## Recommandation

Corriger en priorité les points 1 et 2, puis compléter les tests du point 3. Les points 4 et 5 sont des nettoyages mineurs. Après ces corrections, la branche sera prête pour fusion.
