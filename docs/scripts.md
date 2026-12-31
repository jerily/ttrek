# Run scripts and generate builds

[Documentation](readme.md) · [Project overview](../readme.md)

Use named scripts to run commands supplied by a project or an installed package.
You can also generate a build script that runs without ttrek.

## Run project scripts

Project scripts can contain inline shell text or reference an existing executable
file, with optional preset arguments:

```json
"scripts": {
  "prepare-linux-amd64-glibc": {
    "file": "bin/prepare-linux.sh",
    "args": ["amd64", "glibc"]
  }
}
```

ttrek resolves `file` relative to the directory containing `ttrek.json`, even
when you run the script from a subdirectory. Files must be regular and
executable. ttrek rejects absolute paths, `..` components and symbolic links.
It executes the original file, preserving its shebang, `$0` and `BASH_SOURCE`.

Commands and named scripts start in the directory where you invoked
`ttrek run`. For example, if you run the script above from `tests/`, ttrek
finds `bin/prepare-linux.sh` at the project root and starts it in `tests/`.
Project `preInstall` and `postInstall` hooks also accept file references and
start in the directory where you invoked `ttrek install`.

`args` must be an array of strings. Preset arguments precede any arguments
passed after `--`; both are passed literally without shell expansion.
For example, `ttrek run -script upload-prod -- 1.1.0` supplies the configured
`prod` argument followed by `1.1.0`. `scripts describe` reads the referenced
file, and editing other scripts preserves the reference in `ttrek.json`.

The optional `package` field selects the base directory for `file`:

| Script definition | Base directory |
| --- | --- |
| `{"package":"<self>","file":"bin/start.sh"}` in a project | The project directory containing `ttrek.json` |
| The same definition in an installed recipe | `$PROJECT_INSTALL_DIR/lib/<package-name><installed-version>/` for the package declaring the script |
| `{"package":"my-tool","file":"bin/check"}` in either | The versioned directory for the installed `my-tool` package in the selected environment |

Use the literal `"<self>"` for the owner. The name `"self"` selects an installed
package named `self`. The package must install the referenced executable at the
specified path. Both `run` and `scripts describe` look up the exact installed
version in the manifest, including after an update. `args` works in all three forms.

## Run installed package scripts

Recipes can define a `scripts` object mapping names to shell script strings or
file references with optional preset arguments, for example:

```json
"scripts": {
  "demo-csv": {"file": "run-demo.sh", "args": ["csv"]},
  "demo-json": {"file": "run-demo.sh", "args": ["json"]}
}
```

As with project scripts, `args` must be an array of strings; presets precede
runtime arguments and are passed literally. The script's shebang is preserved.
Without a `package` field, referenced UTF-8 files must be regular files directly in the version's recipe
directory; paths and symbolic links are rejected. Local and hosted registries
resolve these references to script bodies before installation. With a `package`
field, registries preserve the reference and the installed file runs in place.
Both forms work offline.
Installation saves the exact version and scripts in
`ttrek-venv/ttrek-manifest.json`, alongside the package's installed file list:

```sh
ttrek install openacs@5.10.1
ttrek scripts -package openacs ls
ttrek scripts -package openacs describe init-local
ttrek run -package openacs -script init-local
ttrek run -package openacs -script start-local
```

Execution and inspection use installed metadata without registry access. Updates
replace cached scripts and uninstall removes them. Packages installed before
this support require `ttrek install -force PACKAGE` using a registry recipe
that supplies the scripts. A plain install of an already installed version does
not refresh its metadata. Use the same `-u` or `-g` mode for all commands when
working with those environments.

Without `-package`, script commands use the project's `ttrek.json` as before.
Package scripts support `ls` and `describe`; `add` and `del` edit project scripts
only. Installing a recipe does not automatically execute its named scripts or
copy them into the project spec.

Package scripts also keep the caller's working directory. ttrek launches named
scripts using `$SHELL` and honors an executable script's shebang. Use
`$PROJECT_HOME` for files at the project root and `$PROJECT_INSTALL_DIR` for
installed files. `PATH` and `LD_LIBRARY_PATH` select that environment.
Keep databases, uploads and other runtime data outside `ttrek-venv`.

Named scripts accept positional arguments after `--`, for example
`ttrek run -package my-app -script start -- --port 3015 --data-dir "my data"`.
Arguments retain spaces, empty strings and shell metacharacters; they are not
evaluated as shell code. Script bodies can read `$1`, `$2`, and so on, or forward
them with `"$@"`. Options after `--` belong to the script, including `-u`, `-g`,
`-package` and `-script`. Use `ttrek run -- COMMAND ARGS...` for the same protection
when invoking a command directly. Arguments to named scripts require `--`.

## Generate a standalone build script

```sh
ttrek gen-script > build.sh
ttrek gen-script -shell sh -static jinja2-tcl > build-static.sh
bash build.sh
```

`gen-script` defaults to Bash, supports `sh`, and replaces `install -bootstrap`.

Recipes keep downloading and extraction as separate steps:

```json
[
  {"cmd": "download", "url": "https://example.com/crt-v1.0.tar.gz", "filename": "crt-v1.0.tar.gz"},
  {"cmd": "unpack", "filename": "crt-v1.0.tar.gz", "destination": "crt/library"}
]
```

`filename` is relative to `$DOWNLOAD_DIR` and defaults to `$ARCHIVE_FILE`.
`unpack.destination` is relative to `$SOURCE_DIR` and defaults to that directory
for recipes without named sources.
Paths are literal; absolute paths and `..` components are rejected. Parent
folders are created as needed, and extraction strips the top-level directory.
These default forms do not change `SOURCE_DIR` or `ARCHIVE_FILE`.

Packages can name independent source trees and explicitly select one for building:

```json
[
  {"cmd": "unpack", "filename": "aws-sdk-cpp-1.11.924.tar.gz", "as": "sdk", "shared": "aws-sdk-cpp-1.11.924", "select": true},
  {"cmd": "unpack", "filename": "tools.tar.gz", "as": "tools"},
  {"cmd": "unpack", "filename": "extras.tar.gz", "into": "tools", "destination": "vendor"}
]
```

`as` declares a recipe-local source name. Names are case-sensitive, have 1–64
letters, digits or underscores, and start with a letter or underscore. A name
can be declared only once among enabled steps. `into` refers to an already
prepared **private** named tree; `destination` is relative to that tree. `as`
cannot be combined with `into` or `destination`.

`select` is a boolean, defaults to `false`, and requires `as` or `into`.
Only `select: true` changes `SOURCE_DIR`, after successful extraction, to the
named tree's root (not its `destination` subdirectory). Preparing another tree,
adding an archive, or downloading a file otherwise leaves the selection alone.
There is no special source name or separate selection command.

In recipes using named sources, unpacks without `as` or `into` always target
the original package source directory, even after selecting another tree.
Recipes without these new fields retain their existing behavior, including
explicit `SOURCE_DIR` assignments. Local project builds skip source retrieval
and selection, continuing to use the project's own sources.

Private named trees live under
`$ROOT_BUILD_DIR/named-source/<package>-<version>/<name>` and are cleared when
their `as` declaration runs again. Multiple archives can be assembled there:

```json
[
  {"cmd": "unpack", "filename": "sdk.tar.gz", "as": "core", "select": true},
  {"cmd": "unpack", "filename": "crt.tar.gz", "into": "core", "destination": "crt/aws-crt-cpp"}
]
```

`shared` requires `as`. Every participating recipe must use the same `shared`
key and archive contents; their local names may differ. The key has 1–128
letters, digits, `.`, `_`, `+`, or `-`, starting with a letter or digit. The
resolved tree is `$ROOT_BUILD_DIR/shared-source/<key>/<archive-sha256>/source`.
Normal installs keep both source locations inside `ttrek-venv/build`, and
standalone scripts inside their `build` directory. Build and log directories
remain private to each package. Ordinary package source cleanup never removes
shared trees.

Preparation is locked, extracts into a temporary directory, and publishes a
completion marker and read-only source tree together. Failed or interrupted
extractions are retried; changed archive contents get a new entry. Recipe
downloads are published atomically so concurrent packages cannot read a partial
download. A download step's optional `sha256` pins the bytes from the upstream
or mirror. Generated scripts use `sha256sum` for archive checksums. Native
installs use the bundled thashlib. Both require `flock` or Perl for shared
preparation.

Shared trees cannot be targets of `into`. `patch`, `git`, and `autogen` are
rejected while the selected source is shared; they remain available on private
trees in the same recipe. Named-source recipes cannot override `SOURCE_DIR`
or the internal source variables through `env_variable`. Other build commands
must respect read-only sources and put generated files into `BUILD_DIR`.
Permissions catch accidental writes; this is not a sandbox for untrusted recipes.
Old hash entries remain available to other builds; remove the shared cache only
when no builds are using it. Read-only directories need write permission restored
before removal.

Older ttrek binaries ignore the new unpack fields. The AWS service recipes,
which unpack one SDK archive and pass `SOURCE_DIR` to CMake, therefore continue
to build with private sources on older binaries. Recipes that need independent
named trees or `into` assembly require the new implementation for that layout.

`cmake_config.source` selects another CMake project directory; it defaults to
`$SOURCE_DIR` and supports build-directory variables, such as
`"source": "$DOWNLOAD_DIR/service-build"`. This lets a standalone build project
use unmodified upstream sources and installed dependencies.

After upstream download attempts fail, native and generated-script builds try
`/download/<package>-<version>-<sha256-of-source-url>.archive` on ttrek.sh.
An explicit `filename` is URL-encoded in the query string for server logging.
It does not affect the mirror key. The endpoint redirects to a signed S3 URL.
The URL digest identifies the source; it does not verify the downloaded bytes.
Direct `ttrek download URL FILE ?RECIPE-VERSION ?FILENAME??` calls use the mirror
only when a recipe identifier is supplied.

A recipe with `"build": {"default": []}` is a dependency-only metapackage.
When an installed bundle changes to such a recipe, ttrek backs up and removes
the bundle's files before building its new dependencies. This lets those
dependencies own the files they install, so removing the umbrella later does
not remove their libraries. Failed migrations restore the original bundle's
files and retain the normal interrupted-install recovery behavior.
It resolves dependencies, embeds patches, and writes only the completed script to
stdout. Generation is read-only; hooks and builds run when you execute the script.
The script installs into `build/install` beside itself and needs no ttrek binary.
It rebuilds packages on each run. Use `-strategy latest|favored|locked` to select versions.

`-static` enables the `+static` USE flag. Recipes use `"if": "+static"` for optional
static build settings; without the flag, their normal defaults apply.
Static Tcl extensions are archives for embedding; an application must register their init functions.

Use `-registry` to select package sources when generating a script; see
[local registries](registries.md#use-a-local-registry).
