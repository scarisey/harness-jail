## Revue de code : `feat/allowList` (`f164096`)

**Verdict :** la conception est solide et la fonctionnalité fonctionne. La frontière via socket Unix, les valeurs par défaut fail-closed, la priorité des variables d'environnement du proxy et le test de VM sont tous bons. Je corrigerais les problèmes ci-dessous avant de fusionner, principalement la portée des ports `CONNECT` et le `NO_PROXY` forcé à vide, qui affecte la recette documentée opencode/litellm.

> **État courant (HEAD `9ba14a1`) :** voir la section « État des correctifs » plus bas. Les points élevés #1–#2 et les points moyens #3–#8 sont corrigés ; #9 et #10 restent à traiter ; #11 est documenté.

### Vérifications effectuées

- Compilation et exécution de `checks.x86_64-linux.nixos-harness-network-filter` sous TCG (KVM indisponible) : **réussi** — hôte autorisé, sous-domaine générique, hôte refusé, refus avec casse mixte et échec de connexion directe.
- Compilation de `checks.x86_64-linux.harness-network-filter-glob` : **réussi**.
- Exécution de la vérification de formatage Alejandra sur les 5 fichiers Nix modifiés : **réussi**.
- Vérification du code source de tinyproxy 1.11.3 : `FilterType fnmatch` est sensible à la casse quel que soit `FilterCaseSensitive`, la correspondance ne porte que sur l'hôte avec `FilterURLs Off`, l'absence de `ConnectPort` autorise **tous** les ports CONNECT, et les requêtes refusées sont journalisées à `LOG_NOTICE`.

---

## État des correctifs (HEAD `9ba14a1`)

La revue portait sur la base `f164096`. Les correctifs ont été découpés en commits séparés ; cette section reflète l'état courant de la branche.

| Point | État |
| --- | --- |
| Élevé #1 | Corrigé par `4d9665c` : option `networkFilter.connectPorts` (défaut `[443]`), configuration `ConnectPort` et documentation mise à jour. |
| Élevé #2 | Corrigé par `b6f9e8a` : `networkFilter.noProxy` configurable, défaut `localhost,127.0.0.1,::1`, documentation du compromis loopback, et test d'intégration réel `9ba14a1`. |
| Moyen #3 | Corrigé par `d40ec3f` : processus hôte lancés avec `env -i` et un `PATH` minimal. |
| Moyen #4 | Corrigé par `d7814d7` : arrêt des groupes de processus, repli `KILL`, relais supervisé et documentation des orphelins après `SIGKILL`. |
| Moyen #5 | Corrigé par `dc09209` : disponibilité vérifiée de bout en bout (socket Unix, pont, tinyproxy) des deux côtés. |
| Moyen #6 | Corrigé par `7fede4e` : seul `proxy.sock` est monté dans le sandbox. |
| Moyen #7 | Corrigé par `21deab4` : `LogLevel Warning`, journalisation des refus supprimée. |
| Moyen #8 | Corrigé par `15c8091` : jeu de caractères conservateur et limite de 255 octets. |
| Moyen #9 | **Non corrigé** : la correspondance reste `fnmatch` sensible à la casse. Le comportement et l'avertissement sont explicites dans `options.nix` et le README ; aucun changement de code n'a été fait. |
| Moyen #10 | **Non corrigé** : `localPort = 8888` reste codé en dur et le choix de l'adresse hôte `127/8` n'a pas de nouvelle tentative. |
| Moyen #11 | Documenté par `276f00d` : exposition du proxy local sur un hôte partagé. Le code est inchangé. |

### « Faible / détails »

Déjà traités :

- Documentation du répertoire `${XDG_RUNTIME_DIR:-/tmp}` et des processus `tinyproxy`/`socat` orphelins après `SIGKILL` (`d7814d7`).
- Affirmation sur SSH/TCP brut corrigée dans le README et `options.nix` (avec #1).
- Avertissement sur le rebinding DNS et les adresses privées/link-local ajouté (`15c8091`).

Toujours ouverts :

- La formulation « Set `enableNetwork = true` to share the host network namespace » n'est pas reformulée.
- Pas de support ni de documentation pour un proxy d'entreprise/amont (`Upstream`).
- Pas de `User`/`Group` explicite pour tinyproxy si le wrapper tourne en root.
- `modules/harness/sandbox.nix` : `wait` puis `exit $?` reste du code mort sous `set -e`.
- Pas de nuance sur `ALL_PROXY` (proxy SOCKS pour certains outils).
- Le repli de `mktemp` ne vérifie pas que `XDG_RUNTIME_DIR` est inscriptible.
- `harness-network-filter-glob` ne teste que la sérialisation, pas la sémantique de `fnmatch`.
- Le démon redémarre toutes les 5 s sans limitation.

### Lacunes des tests

Le point 1 (intégration réelle) est couvert par `9ba14a1` : check `nixos-harness-network-filter-opencode`, vrai `pkgs.opencode`, service OpenAI-compatible local à l'hôte, échec vérifié de l'accès direct puis succès via le proxy, et validation du `NO_PROXY` loopback avec `--standalone`.

Les points 2 à 9 restent ouverts (priorité des variables d'environnement au runtime, chemin CONNECT/HTTPS, nettoyage, sémantique de `fnmatch`, modes démon/Home Manager, robustesse de la casse, assertion réseau direct). Les checks statiques existants couvrent déjà une partie du point 5 (validation des motifs) et la sérialisation de `noProxy`.

---

## Élevé

### 1. `CONNECT` est autorisé vers tous les ports, ce qui contredit la documentation

`modules/harness/network-filter.nix:75-89` ne configure aucun `ConnectPort`. Dans tinyproxy 1.11.3, `connect-ports.c` renvoie « autorisé » lorsqu'aucun `ConnectPort` n'est configuré :

```c
/* The absence of ConnectPort options ... means that all ports are allowed for CONNECT. */
if (!connect_ports) return 1;
```

Ainsi, un client dans le sandbox peut `CONNECT` vers n'importe quel port TCP d'un hôte autorisé. Cela signifie que SSH, SMTP, Redis, DNS-over-TCP, etc. sont joignables si le client implémente `CONNECT` — et non « indisponibles » comme affirmé dans :

- `README.md:292-296`
- `README.md:593-597`
- `modules/harness/options.nix:98-100`

**Recommandation :** ajouter `ConnectPort 443` (idéalement une option `networkFilter.connectPorts`) et mettre à jour la documentation. Ajouter un test utilisant `curl --proxytunnel` vers un port autre que 443 pour verrouiller le comportement attendu.

### 2. Le `NO_PROXY` forcé à vide peut casser le harness principal et rend la recette `127.0.0.1` peu fiable

`network-filter.nix:59-60` force `NO_PROXY=""` / `no_proxy=""`, et `sandbox.nix:154-158` les applique en dernier, donc les utilisateurs ne peuvent pas les remplacer.

Deux problèmes :

- La documentation d'OpenCode exige `NO_PROXY=localhost,127.0.0.1,::1` car le CLI communique avec son service d'arrière-plan via HTTP local. Forcer un `NO_PROXY` vide peut router ce trafic localhost vers le proxy de l'hôte, où le service n'existe pas. La recette du README à `README.md:574-597` combine opencode avec `"127.0.0.1"` dans la liste d'autorisation, donc la configuration documentée est à risque.
- `net/http.ProxyFromEnvironment` de Go contourne **toujours** la boucle locale quel que soit `NO_PROXY`, donc `README.md:298-300` (« autoriser `127.0.0.1` rend tous les ports locaux de l'hôte joignables via le proxy ») n'est pas vrai pour les clients Go. Le comportement de contournement de la boucle locale dépend du client.

Il n'existe pas non plus d'environnement unique permettant à la fois de proxifier la boucle locale de l'hôte (pour un LiteLLM local à l'hôte) et de contourner la boucle locale du sandbox (pour le service local d'opencode) ; les deux sont `127.0.0.1`, et `NO_PROXY` ne peut pas les distinguer de manière fiable par port.

**Recommandation :** rendre `NO_PROXY`/`no_proxy` configurable (`networkFilter.noProxy`) plutôt que codé en dur, choisir une valeur par défaut documentée, et ajouter un test d'intégration avec le vrai `pkgs.opencode` plus un LiteLLM local à l'hôte. Au minimum, documenter le compromis et nuancer les affirmations sur la boucle locale. Ajouter aussi `"localhost"` à l'exemple si `127.0.0.1` est censé être utilisable.

---

## Moyen

### 3. Le proxy de l'hôte hérite de tout l'environnement de l'appelant

`network-filter.nix:91-99` lance `tinyproxy` et `socat` directement depuis l'environnement du shell de l'utilisateur. Comme ce sont des processus de l'hôte exposés au réseau, ils héritent de `LD_PRELOAD`, `LD_LIBRARY_PATH`, `SOCAT_*`, `TMPDIR`, etc. C'est l'environnement de l'utilisateur lui-même, donc ce n'est pas une évasion du sandbox, mais c'est une surface d'attaque évitable pour un module axé sur la sécurité.

**Recommandation :** lancer les deux avec un environnement minimal, par exemple `env -i PATH=... tinyproxy ...` et `env -i PATH=... socat ...`.

### 4. Le nettoyage est incomplet en cas d'arrêt anormal

`network-filter.nix:125-144` ne nettoie qu'avec `EXIT`/`INT`/`TERM`. Sur `SIGKILL`, les processus hôte `socat` et `tinyproxy` survivent, et le README ne prévient que du répertoire obsolète (`README.md:704-708`). Détails supplémentaires :

- `kill` utilise `TERM` sans repli sur `KILL` ; un proxy bloqué peut faire suspendre `wait`.
- Le `socat` de pont est démarré avec `fork`, donc tuer uniquement le parent ne tue pas nécessairement les enfants par connexion.
- Dans `sandbox.nix:179`, le piège `TERM`/`INT` est remplacé après le démarrage ; `EXIT` nettoie toujours, mais la séparation est fragile.
- Dans `network-filter.nix:148-155`, le `socat` relais dans le sandbox est un enfant en arrière-plan du processus qui est ensuite `exec`-é. Une commande enveloppée qui appelle `wait` attendra indéfiniment ce relais de longue durée. Le détacher (`setsid`, `disown` ou double-fork) ou l'intégrer clairement au cycle de vie du processus.

**Recommandation :** tuer le groupe de processus, ajouter un repli `KILL`, détacher le `socat` relais et documenter que `SIGKILL` laisse des processus proxy sur l'hôte. Pour le chemin du démon systemd, `KillMode=control-group` couvre cela, mais pas l'utilisation interactive/devenv.

### 5. Les vérifications de disponibilité ne valident pas toute la chaîne

`network-filter.nix:101-122` teste `tinyproxy` directement et vérifie que `proxy.sock` existe, mais n'exerce jamais la socket Unix ni le pont. `relayScript` (`157-173`) vérifie seulement que son propre écouteur TCP est actif ; il ne vérifie pas le chemin `UNIX-CONNECT`. Un montage de bind cassé ou un pont mort passe donc le démarrage et échoue plus tard avec une erreur de connexion générique.

**Recommandation :** après le démarrage des deux côtés, effectuer une requête de bout en bout à travers la socket (par exemple une requête vers un hôte sentinelle qui doit renvoyer `403`), ou au moins se connecter via le pont dans la boucle de disponibilité.

### 6. Tout le répertoire du proxy est monté dans le sandbox

`sandbox.nix:139` fait `--ro-bind "$proxy_dir" /run/harness-jail`, exposant `tinyproxy.conf`, `tinyproxy.log`, `bridge.log` et le fichier PID au sandbox. Le sandbox n'a besoin que de `proxy.sock`. Cela divulgue la liste d'autorisation et les internes du proxy et donne au sandbox un accès en lecture à des journaux qu'il peut influencer.

**Recommandation :** créer un sous-répertoire dédié à la socket et ne monter que celui-ci, ou monter uniquement `proxy.sock` dans `/run/harness-jail`.

### 7. La journalisation des requêtes refusées à `LogLevel Notice` peut croître sans limite

`network-filter.nix:83` définit `LogLevel Notice`, et tinyproxy journalise chaque requête refusée à `LOG_NOTICE` (`reqs.c:488`). Un harness qui frappe de façon répétée des hôtes refusés peut remplir le disque pendant la durée de la session, et `bridge.log` n'est pas non plus plafonné.

**Recommandation :** utiliser `LogLevel Warning` (qui supprime l'avis de refus), plafonner ou faire tourner le fichier, ou journaliser vers `/dev/null` et se fier au code de sortie. Si l'observabilité des refus est importante, limiter le débit ou envoyer vers le journal systemd.

### 8. La validation des motifs est incomplète

`network-filter.nix:32-37` rejette les chaînes vides et les espaces/`#`, mais :

- `\v` et `\f` ne sont pas rejetés, malgré le message indiquant « whitespace ».
- Il n'y a pas de limite de longueur. tinyproxy lit les lignes du filtre dans un tampon fixe de 512 octets, donc un motif très long est silencieusement tronqué — généralement fail-closed, mais difficile à diagnostiquer et pas manifestement sûr.
- `#` est rejeté n'importe où, alors que tinyproxy ne le traite comme commentaire qu'en début de ligne. C'est plus strict que nécessaire mais inoffensif.

**Recommandation :** valider selon un jeu de caractères conservateur pour les globs d'hôtes et une longueur maximale en octets, et mentionner les mises en garde de canonicalisation (point final, IDN/punycode).

### 9. La correspondance sensible à la casse est un piège documenté

`FilterType fnmatch` est sensible à la casse et ignore `FilterCaseSensitive` (confirmé dans `filter.c`). La documentation est honnête à ce sujet, et le fail-closed est correct, mais le DNS est insensible à la casse, donc un client légitime envoyant `API.example.com` est refusé. C'est surprenant pour une liste d'autorisation d'hôtes.

**Recommandation :** soit conserver `fnmatch` et définir explicitement `FilterCaseSensitive Yes` pour documenter l'intention, soit passer à `FilterType ere` avec `FilterCaseSensitive No` (en convertissant les globs en regex dans Nix). Si le comportement actuel est conservé, envisager un avertissement plus fort dans la description de l'option et le README.

### 10. Le port fixe `8888` et l'adresse d'hôte aléatoire n'ont pas de nouvelle tentative

`network-filter.nix:15` code en dur `8888` à la fois côté sandbox et côté hôte. Dans le sandbox, un service enveloppé qui veut écouter sur `8888` entre en conflit avec le relais ; sur l'hôte, une collision avec l'adresse aléatoire `127/8` d'une autre exécution du harness provoque un échec de démarrage sans nouvelle tentative. Les clients modernes peuvent aussi être surpris par le port fixe.

**Recommandation :** rendre le port configurable (ou choisir un port éphémère côté sandbox), et réessayer quelques fois la liaison de l'adresse hôte avant d'échouer.

### 11. Le proxy est un proxy ouvert local (destinations autorisées uniquement)

`Allow 127.0.0.1` (`network-filter.nix:80`) accepte tout processus local. L'adresse aléatoire `127/8` est scannable par d'autres utilisateurs locaux, et il n'y a pas d'authentification. Sur une machine mono-utilisateur, le risque est faible, mais sur un hôte partagé, cela permet à un autre utilisateur d'utiliser le proxy de la liste d'autorisation (et, si `127.0.0.1` est autorisé, d'atteindre des services locaux à l'hôte).

**Recommandation :** soit documenter ce point, soit ajouter un `BasicAuth` optionnel avec un identifiant par exécution intégré à l'URL du proxy, soit lier le côté hôte uniquement à une socket Unix.

---

## Faible / détails

- `README.md:704-708` : le répertoire obsolète peut se trouver sous `${XDG_RUNTIME_DIR}`, et pas seulement `/tmp` ; mentionner aussi les processus hôte `socat`/`tinyproxy` orphelins après `SIGKILL`.
- `README.md:247-248` : « Set `enableNetwork = true` to share the host network namespace » est contredit trois lignes plus bas lorsque des motifs sont définis ; reformuler en « activer l'accès réseau ».
- `README.md:292-296` / `options.nix:98-100` : corriger l'affirmation sur SSH/TCP brut (voir Élevé #1).
- Ajouter un avertissement sur le rebinding DNS et les IP privées : le filtre correspond aux noms, pas aux adresses résolues, donc un nom d'hôte autorisé résolvant vers `169.254.169.254`, `10/8`, `127/8`, etc. peut atteindre des services internes.
- Utilisateurs derrière un proxy d'entreprise/amont : le `tinyproxy` généré n'honore pas le `HTTP_PROXY` de l'hôte ; ajouter le support `Upstream` ou documenter que le filtrage contourne le proxy d'entreprise.
- Si le wrapper peut être exécuté en root, définir explicitement `User`/`Group` pour tinyproxy ou refuser root ; sinon `socat` s'exécutera aussi en root.
- `sandbox.nix:180-181` : avec `set -e`, un `wait` en échec provoque la sortie avant `exit $?` ; inoffensif, mais `exit $?` est effectivement du code mort.
- `ALL_PROXY=http://...` est valide pour curl/Bun, mais certains outils supposent que `ALL_PROXY` est un proxy SOCKS ; la documentation pourrait préciser que `HTTP_PROXY` est la variable canonique.
- Le repli `mktemp` (`network-filter.nix:67-71`) vérifie que `XDG_RUNTIME_DIR` existe mais pas qu'il est inscriptible ; le message d'échec est simplement celui de `mktemp`.
- La vérification `harness-network-filter-glob` (`flake.nix:103-106`) ne compare que la sérialisation du fichier, pas la sémantique de `fnmatch` ; le nom suggère plus que ce qu'elle teste. La renommer ou ajouter de vrais cas de correspondance.
- Le message de commit dit « whitelisting » ; le code et la documentation utilisent systématiquement « allowlist ».
- Le service démon (`nixos.nix:64`) redémarre toutes les 5 s en cas d'échec de démarrage du proxy ; envisager une limitation ou une erreur claire.

---

## Lacunes des tests

Le nouveau test de VM est une bonne base fonctionnelle. J'ajouterais :

1. **Intégration réelle :** `pkgs.opencode` + un LiteLLM/service local à l'hôte à travers le filtre. C'est le plus important car cela détecterait le problème `NO_PROXY`/boucle locale.
2. **Priorité des variables d'environnement :** définir `environment.HTTP_PROXY = "http://127.0.0.1:9"` et/ou le placer dans `environmentFile`, puis vérifier que les hôtes autorisés fonctionnent toujours (prouve « appliqué en dernier »).
3. **Chemin CONNECT/HTTPS :** `curl --proxytunnel` ou un serveur HTTPS ; vérifier aussi le comportement attendu pour un port CONNECT autre que 443.
4. **Nettoyage :** après la sortie de `harness`, vérifier l'absence de répertoire `harness-jail-proxy.*` et de processus `tinyproxy`/`socat` restants.
5. **Échecs d'évaluation :** `networkFilter.patterns` avec `enableNetwork = false` ; motifs vides/espaces/`#`/trop longs.
6. **Sémantique de `fnmatch` :** correspondance réelle pour `?`, `[abc]`, `[!abc]`, pas seulement le fichier de filtre sérialisé.
7. **Modes démon et Home Manager :** le test actuel utilise `daemon = false` ; le chemin démon systemd/NixOS (utilisateur différent, `XDG_RUNTIME_DIR`) et le service utilisateur Home Manager ne sont pas testés avec le filtrage.
8. **Robustesse du test de casse :** l'assertion sur la casse mixte dépend de la conservation de la casse de la ligne de requête par curl. Cela fonctionne avec curl actuel, mais une requête brute (bash `/dev/tcp` ou `socat`) rendrait le test déterministe.
9. **Assertion sur le réseau direct :** le test actuel est correct ; envisager aussi de vérifier l'absence de route/DNS plutôt que de se fier uniquement à un port local refusé.

---

## Points positifs

- Le sandbox conserve son espace de noms réseau isolé ; la socket Unix est l'unique chemin de sortie. C'est la bonne architecture.
- Le comportement fail-closed est cohérent : `FilterDefaultDeny Yes`, l'échec de démarrage du proxy interrompt, et les applications qui ignorent les variables proxy n'ont pas de route.
- Les variables du proxy sont appliquées en dernier, après `environment` et `environmentFile`, donc elles ne peuvent pas être redirigées.
- La validation des motifs rejette le principal vecteur d'injection (`\n`, `\r`, `#`), et les motifs vides sont rejetés.
- La documentation est détaillée et le test de VM couvre les principaux chemins autorisé/refusé.
- Le formatage passe.

**Bloqueurs de fusion suggérés :** Élevé #1 et #2, plus les éléments de nettoyage et de disponibilité si cela doit servir de frontière de sécurité. Le reste peut être traité en suivi.
