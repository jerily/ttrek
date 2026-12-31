# Use ttrek

[Documentation](readme.md) · [Project overview](../readme.md)

Start with the [installation guide](install.md) if you do not have ttrek yet.
A package is a reusable library or tool; its dependencies are the other packages
it needs to work. A registry is the catalog ttrek uses to find them.

## Create a project

```sh
mkdir my-app
cd my-app
ttrek init -y
ttrek install -y tcl tjson
```

`ttrek.json` records the packages your project asks for. `ttrek-lock.json`
records the selected versions. Installed packages live in `ttrek-venv/local`
inside the project.

To open Tcl with those packages available:

```sh
ttrek run tclsh9.1
```

At the Tcl prompt, try `package require tjson`. To install an existing project's
declared packages, run `ttrek install -y` from its directory.

`ttrek run` keeps your current directory. For example, from a project's
`tests/` directory, `ttrek run tclsh9.1 all.tcl` runs `tests/all.tcl` with
the project's installed packages.

To work interactively with installed tools, run `ttrek activate`. This opens
Bash or Zsh in your current directory with a `(ttrek)` prompt and the same `PATH`,
`LD_LIBRARY_PATH`, `PROJECT_HOME` and `PROJECT_INSTALL_DIR` as `ttrek run`.
The invoking Bash or Zsh is detected on Linux and macOS, with `$SHELL` and then
Bash as fallbacks. Your shell's startup files are loaded before activation,
including Zsh's `.zshenv`, `.zshrc`, and custom `ZDOTDIR`. Use `deactivate` to restore the
shell's environment and prompt, or `exit` / Ctrl-D to return to your original
shell. `ttrek activate -u` and `-g` select user and global installations.
See `ttrek help activate` for prompt settings and environment markers.

## Clone package sources

```sh
ttrek clone tsession
ttrek clone tsession@1.1.0 -outdir ./my-session
```

`clone` downloads and unpacks the newest matching source archive into `./PACKAGE`
or the directory specified by `-outdir`. The destination must be new or empty.
It works outside projects and supports the usual version constraints and registry
options. Dependencies, patches, hooks and build commands are not run. Recipes
without a source archive report an error. See `ttrek help clone` for details.

## Install, preview and update

From the same project directory, preview changes before installing them:

```sh
ttrek pretend tjson twebserver
ttrek install tjson twebserver
ttrek update
```

`pretend` reads the project's `ttrek.json`, optional `ttrek-lock.json` and installed manifest, resolves
against the live registry, and prints the same installation plan as `install`.
It does not create a venv, modify project files, run hooks, install packages,
or initialize/send telemetry. It supports `-force` and
`-strategy latest|favored|locked`; use `-strategy latest` to preview update behavior.
With no package arguments it resolves existing project requirements.
Resolution conflicts and malformed/failed metadata requests return a nonzero exit.

### Development dependencies

`install -save-dev PACKAGE` (or `-D`) records
explicitly named packages in `devDependencies`. Existing runtime dependencies
move to that section even if no rebuild is needed. Plain install and update
resolve both sections in the root project and preserve their classification.
Like npm, installed packages contribute only their `dependencies`; their
`devDependencies` are ignored, even when the package is a root devDependency.
Transitive packages stay in the lockfile and share the project's installation
prefix. A development tool should declare the packages needed by its commands
as dependencies, while the consuming project declares the tool as a devDependency.
Uninstall removes direct entries from either section. A package name must occur
in only one root-project section; duplicate names across those sections are rejected.

### Rebuilds and version selection

Comma-separated bounds must have a common version. For example,
`ttrek pretend 'tcl@>9.1.0,<9.0.0'` reports a resolution conflict on the Tcl
branch. Earlier releases could treat this empty intersection as unconstrained.

USE flags belong to each installation. Configure them with
`ttrek use-flags set +static -debug`, inspect them with `ttrek use-flags ls`,
or clear them with `ttrek use-flags set`. The settings live in the installation's
`ttrek-manifest.json`; `ttrek.json` is never a source of flag settings.
`use-flags add -u +static` selects the user installation, and `-g` selects the
global installation. See `ttrek help use-flags` for the full command syntax.
Changing flags saves settings; the next install or update applies them.

`install -force PACKAGE` rebuilds that package and its transitive reverse
dependencies. Changed versions and USE flags also rebuild affected dependents,
in dependency order, while unchanged forward dependencies remain installed.
Targeted updates prefer locked versions outside the request when compatible;
`update` without package arguments considers the entire dependency graph.
See `ttrek help install` for all install options and strategies.

Successful installs and updates remove each package's private sources, patches
and build directory as it finishes. Shared source trees and downloads are kept
until the whole operation succeeds, so packages can reuse them, then those
caches are removed. Logs and generated install scripts remain. Failed packages
retain their source and build files, and failed operations retain shared caches.
Use `ttrek install -keep PACKAGE` or `ttrek update -keep` to keep build artifacts for
that invocation. No-op or cancelled commands do not clean caches. The root
project's own sources and build directory, and standalone `gen-script` builds,
are unaffected.

After a confirmed, successful install, update, or uninstall, ttrek prunes empty
directories below the environment's `local/` prefix, deepest first. This also
cleans up directories left by previous versions when every package is up to date.
Directories containing hidden files are retained, and symlinks are skipped.

### Lockfiles and installed state

The lockfile records resolution choices. Installed state comes from
`ttrek-venv/ttrek-manifest.json`: each package records its version, files, `iuse`,
`use`, `requires`, and scripts. A lockfile copied into a fresh checkout does not
skip installation. Missing files or mismatching installed versions/flags trigger
reinstallation.
The manifest's top-level `useFlags` array holds the requested installation
settings. `iuse` declares unsigned names, for example `["local"]`; it does not
set their values. Each package's manifest `use` array records the effective signed
value of every `iuse` name at the last successful build. Absent flags are disabled,
so `"if": "-local"` matches by default and `"if": "+local"` requires `+local`.
Multiple whitespace-separated conditions are ANDed. Root `dependencies` and
`devDependencies`, like recipe dependencies, accept conditional objects such as
`{"version": "^1.0.0", "if": "+local"}`. Installation keeps these conditions in
the project spec and only selected packages in the lock. Excluded packages remain
installed until explicitly uninstalled; use a fresh installation for production.
There is no migration of signed `iuse` or settings from `ttrek.json`.
Package entries and settings survive flag edits and failed-build recovery.
The top-level key `useFlags` is reserved and cannot be a package name.
Resolution defaults stay `favored` for install and `latest` for update. Update
selects newer versions within the saved constraints and refreshes the lockfile.

Rollback history lives in `ttrek-venv/.ttrek-git`, accessed explicitly by ttrek.
Existing internal `.git` directories are renamed on the next install/update,
preserving history. No `.git` pointer remains for ordinary Git/editor discovery.
An editor that already registered the old repository may need a reload.

Environment initialization, saving and recovery print short status messages.
Set `TTREK_DEBUG` to see internal commit IDs, reset details and deleted paths.

For registries managed by `ttrek sync`, commands warn when the checkout is behind
its fetched `origin/main` or was last synced over 24 hours ago. The warning
suggests `ttrek sync` for the default registry, or `ttrek sync .` from a custom
registry directory. This uses local metadata; it does not fetch during resolution.

## Search recipes

Search queries the registry website, including when you have a synced checkout.
The default is `https://ttrek.sh/registry`. To search a different website, use
its registry API base URL:

```sh
ttrek search tcl
ttrek search 'web server'
ttrek search -registry https://registry.example.org/api tcll
```

Search works outside a project. Each explicit `-registry` must be an HTTP(S)
URL supporting `GET BASE/search?q=QUERY`. A directory argument produces an error.
Explicit websites take precedence over the nearest project's saved list.
Directory entries in that saved list are skipped. If there
are no HTTP(S) entries, search uses ttrek.sh. `-add-pubreg` appends the
public website to the selected websites.

Queries accept 1–255 ASCII letters, digits, spaces, `.`, `_`, `+` or `-`,
excluding empty queries, `.` and `..`. Each result shows a package name,
optional language labels, and its description. Results from multiple websites
are ranked together, with earlier websites taking precedence for duplicates.

## More commands

Run `ttrek` or `ttrek help` for the command list, or `ttrek help install` for a command's
options. See [registries](registries.md) to choose where packages come from,
and [scripts](scripts.md) to run package commands or generate standalone builds.
