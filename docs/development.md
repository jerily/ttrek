# Development

[Documentation](readme.md) · [Project overview](../readme.md)

## Rules and principles

- `ttrek` owns registry access, USE flags, lockfiles, build scripts, and installation ordering.
- Dependency solving belongs to the standalone [satdepsolver-cpp](https://github.com/jerily/satdepsolver-cpp) C++17 library. The CLI accesses it through the statically linked `satdepsolver-tcl` binding.
- Installation and update use the same provider and planner. Their default strategies remain `favored` and `latest`, respectively; `locked` prevents changing a locked candidate when that version is available.
- Musl releases are static and glibc releases use the host C library. Preserve the existing range syntax, caret behavior (same major), and prerelease policy when changing the provider.
- Search queries registry websites. The CLI validates responses and merges results from ordered HTTP sources.

## Dependency preflight

The Tcl installer reads `check_dependencies.sh` from zipfs and runs it with
`/bin/sh -c`. CMake tracks the shell templates, help text and application modules
as inputs to the embedded archive.

`tcl/recipeChecks.tcl` generates recipe checks. Dependency solving
initially reads version/dependency metadata, not full recipes. Once the install
plan is known, the installer fetches and retains each recipe that needs building,
runs all its external file and CMake/Autoconf checks, and uses those same recipes
for metapackage preparation and installation. `gen-script` uses the same check
generator and inserts the checks before its package builds.

## Solver integration

The executable mounts the Tcl 9.0 standard library and the CLI modules from an
embedded zipfs archive. `tcl/main.tcl` is the dispatcher. The launcher registers
the `satdepsolver-tcl` extension and the `tarchive`, `tgit2`, `thashlib`,
`tjson` and `trequests` packages. The standalone binary carries its interpreter
and these packages. The binding embeds the Tcl version and range rules
used by both the CLI and SAT candidate selection. [Build instructions](build.md)

The provider in `tcl/registry.tcl` supplies available candidates, active
requirements and per-package version preferences. The solver asks for one
package and supplies pending names that can share a registry request.
`tcl/resolve.tcl` orders the selected packages using the dependency edges
returned by the solver. Install, update, preview and standalone script generation
all use this interface. A provider and its metadata cache live for one solve.
[Binding and API](https://github.com/jerily/satdepsolver-tcl)

[The Tcl installer](../tcl/install.tcl) preflights every recipe before prompting,
applies the dependency plan, restores package backups on build failure, and
updates the spec, lock and manifest. Project hooks share the Tcl named-script
runner. The Tcl recipe compiler serves both installation and standalone shell
generation. Tcl records the resulting files, updates project documents and
selects registry sources.

The executable also compiles seven application-owned native files.

| Source | Purpose |
| --- | --- |
| `src/launcher.c` | Mount zipfs, initialize Tcl and the static extensions, and start the CLI. |
| `src/common.c` | Apply the child environment, stream process output and compute SHA-256 with OpenSSL. |
| `src/tclProcess.cc` | Pass argument vectors and installation paths to the process and activation functions. |
| `src/activateShell.c` | Detect the parent shell and hand an inherited startup descriptor and terminal to Bash or Zsh. |
| `src/tclRuntime.cc` | Expose the v1-compatible OS file lock, terminal and host information, libcurl URL parsing and v1 uninstall display order. |
| `src/tclSources.cc` | Open literal download filenames and atomically rename to an exact destination. |
| `src/tclRelease.cc` | Identify the release ABI and verify and replace the executable during self-update. |

The generated `runtime_archive.c` contains the zipfs bytes.

The CLI dispatches all subcommands in `tcl/main.tcl`. Set `TTREK_V1_EXECUTABLE`
to the absolute path of the released 1.9.0 executable when running
`build-ttrek.sh` to test state and lock compatibility in both directions.

## Git snapshots and registry checkouts

`tcl/git.tcl` uses tgit2 to maintain the installation's rollback snapshot.
It opens the separate `.ttrek-git` directory, migrates older `.git` directories,
amends the existing commit and restores interrupted builds under the installation
lock. tgit2 0.3.0 provides separate Git directories, snapshot operations
and repository inspection. The registry reader
uses tgit2 to locate a linked worktree's sync stamp and compare its HEAD with
the last fetched `origin/main`. The `sync` subcommand uses the Git executable
for shallow, single-branch clones and fast-forward pulls, including the user's
Git configuration. [tgit2 release](https://github.com/jerily/tgit2/releases/tag/v0.3.0)

## Archive extraction

`unpack` and `clone` call tarchive 0.1.0. Both strip one wrapping directory
and keep top-level files. The Tcl caller supplies callbacks for extraction
warnings and `TTREK_DEBUG` output. [tarchive release](https://github.com/jerily/tarchive/releases/tag/v0.1.0)

## JSON and HTTP

`tcl/json.tcl` uses tjson for project and registry documents. Typed values
distinguish arrays, objects, strings, numbers, booleans and null.
When an existing document has duplicate keys, lookup uses the first value
and a project rewrite preserves the repeated members. The build backports
the number reader from v1's cJSON so older documents with long numeric
literals can still be read. [Number reader patch](../cmake/patches/tjson-1.0.30.patch)

`tcl/registryClient.tcl` implements package ownership, ordered lookups, search
ranking, capability discovery and batch splitting. Directory requests use the
local registry reader. For HTTP endpoints the Tcl client calls
`tcl/http.tcl`, which supplies the trequests options for that endpoint.
`tcl/telemetry.tcl` builds registration and install-event payloads. Explicit
sources suppress telemetry, including when the public registry is appended.

Artifact transfers write directly to a binary channel through trequests. The
build applies a patch to the pinned trequests source to support that sink,
transfer limits, redirect restrictions and exclusive CA overrides. Self-update
hashes the downloaded file, runs its version probe, and atomically replaces the
executable. [Transport patch](../cmake/patches/trequests-1.3.0.patch) · [Migration plan](tcl-v2-proposal.md#completing-the-tcl-port-with-tjson-and-trequests)

## Tests

CTest uses local registry data, source archives, Git repositories and temporary
HTTP servers; it does not need a running ttrek.sh site or a public registry clone.
`help` compares every embedded help topic with its source document. Help headers
are generated by CMake without relying on GNU-specific `sed` behavior.
`version` checks offline output, registry-aware telemetry status, runtime and
build debug flags, and compatibility with `self-update -version`. `telemetry`
checks opt-out during initialization, installation and updates against a local
HTTP server, including requests made when a machine ID already exists.

`package_solver` runs the embedded CLI against a directory registry fixture and checks
backtracking, dependency order, version preferences, conditional requirements and diagnostics.
`semver` checks the registry's version rules in Tcl. Source builds exercise the same Tcl predicates
through the binding and the SAT solver.

`gen_script` exercises the CLI with a fixture registry, builds shared and static
libraries, and checks patches, dependency order, shell isolation and generation errors.
`local_registry` checks directory registries, saved settings, installs and updates.
`use_flags` checks installation-scoped settings, local/user isolation, validation,
locking, atomic manifest updates, per-package `iuse` arrays, rebuild detection,
and preservation of requested flags during failed-install recovery.
Both tests use temporary home directories and local source archives. CMake prefers
the dependency prefix's `bin/curl` for these tests; set `-DTTREK_TEST_CURL=/path/to/curl`
to select another executable. Build failures include their logs in CTest output.

`registry_sources` checks ordered local/HTTP lookup, source precedence, saved
lists, error handling and installation against an isolated HTTP server.

`shared_sources` checks native installation and Bash/POSIX scripts, shared source
reuse, named-tree selection, multiple unpacks, private build isolation, recipe
validation, failed and killed extractions,
concurrent preparation, changed archives, and the Perl locking fallback.
`source_cleanup` checks per-package cleanup, shared reuse within an operation,
`install/update -keep`, failed and cancelled operations, and root project builds
and hooks. Cleanup also verifies that symlink targets outside the cache survive.

`search_http` checks website fallback, HTTP response validation, explicit directory rejection, saved registry selection, multi-website
ranking and precedence, and read-only behavior. `clone` checks semantic versions,
source archive extraction, output directories, failure cleanup and mirror
fallback without installing dependencies or running build commands.
`install_options` also verifies concise environment messages and `TTREK_DEBUG`
diagnostics during initialization, installation and interrupted-install recovery.
`external_dependencies` verifies whole-plan file/tool checks, literal hints,
platform filtering, generated scripts, and preservation of installed files on
preflight failure. `recipe_dependencies` verifies conditional Autoconf checks
before any package in the plan builds.
`project_scripts` checks project file references, preset and runtime arguments,
hooks, source-file preservation and the release aliases with stub executables.
`activate` compares the interactive environment with `run`, checks deactivation,
prompt settings, quoted paths and user mode, and uses a controlling terminal to
verify job control, Ctrl-C and shell exit status. When Zsh is available,
`activate_zsh` runs the same suite plus ZDOTDIR and .zshenv redirect checks.
Both suites check parent-shell detection against a conflicting SHELL setting.
Set `TTREK_TEST_ZSH` when configuring CMake to test a Zsh outside PATH.

With the website available (or a synced default registry), the optional read-only smoke test verifies
`tjson@1.0.26`, `twebserver@1.47.54`, a Tcl 8.6 pin, unsatisfiable/missing packages,
and that preview leaves the project untouched:

```sh
python3 src/sat-solver/tests/registry_smoke.py build/ttrek
```

See [Build ttrek from source](build.md) for build and CTest commands,
[releases](releases.md) for release checks, and [security](security.md) for
trust boundaries and current limitations.
