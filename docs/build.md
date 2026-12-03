# Build ttrek from source

[Documentation](readme.md) · [Project overview](../readme.md)

Run these commands from the root of the ttrek source checkout.
For platform setup commands, see [Install build tools](install.md#install-build-tools).

Requires C/C++ compilers with C++17, CMake 3.22.1+, Make, Bash, Perl, pkg-config,
curl, tar, Python 3 for tests, and the normal platform development tools. Rust and Cargo are no longer required.

```sh
./build-ttrek.sh
```

The script builds the six pinned native dependencies (zlib, OpenSSL, curl,
Tcl 9.0, libgit2 and libarchive), builds the pinned solver engine and Tcl
binding under `vendor/`, and runs the binding and CLI tests. The complete
source archive includes the submodules. Downloads are cached for reruns.
The build uses Tcl 9.0's zipfs to store the standard Tcl library and application
scripts, shell templates and help topics inside the executable. At startup ttrek mounts the archive at
`//zipfs:/app`. The executable statically links tarchive, tgit2,
thashlib, tjson, trequests and the solver binding. thashlib v0.1.2 streams
file digests in 64 KiB chunks. The bundled tjson uses the cJSON 1.7.19 number
parser to keep long numeric literals compatible with v1. A local patch to
trequests supplies the transfer controls used by the CLI. The resulting executable
runs on end-user machines without a separate Tcl or registry installation.

Dependency release sources: [zlib](https://zlib.net/),
[OpenSSL](https://www.openssl-library.org/source/),
[curl](https://curl.se/download/), [Tcl](https://github.com/tcltk/tcl/releases),
[libgit2](https://github.com/libgit2/libgit2/releases), and
[libarchive](https://github.com/libarchive/libarchive/releases).

Other build controls: `JOBS` (default: 2, suitable for an 8 GB Mac), `BUILD_TYPE`,
`TTREK_BUILD_DIR`, `TTREK_INSTALL_DIR`, `CMAKE`, `CTEST`, `CURL`, and `PYTHON`
(the Python 3 test interpreter). `TTREK_SKIP_DEPS=1` skips building the six native dependencies
when a compatible static prefix exists. The script still prepares the Tcl binding
and runs the CLI suite.
`TTREK_DEPS_ONLY=1` prepares just the six dependencies for a later build.

On macOS, `build-ttrek.sh` uses `MACOSX_DEPLOYMENT_TARGET` for every dependency
and the final executable, defaulting to the build machine's macOS version.
Set it explicitly when targeting an older supported macOS version. CMake receives
the same value explicitly, including when reconfiguring an existing build tree.

If the linker reports objects built for a newer macOS version than the link
target, rebuild all dependencies in fresh build **and** install directories.
Changing the target does not rebuild cached Autoconf objects automatically.
For example, to target macOS 14.0 without deleting an existing build:

```sh
MACOSX_DEPLOYMENT_TARGET=14.0 \
  TTREK_BUILD_DIR="$PWD/build/macos-14-clean" \
  TTREK_INSTALL_DIR="$PWD/local-static/macos-14-clean" \
  ./build-ttrek.sh
```

Use previously unused directory names and leave `TTREK_SKIP_DEPS` unset for
this rebuild. SDK headers can be newer than the deployment target; compiled
dependencies must support the minimum version selected for the executable.

To configure manually after installing dependencies:

```sh
cmake -S . -B build -DCMAKE_INSTALL_PREFIX="$PWD/local-static" \
  -DCMAKE_PREFIX_PATH="$PWD/local-static"
cmake --build build --parallel 2
ctest --test-dir build --output-on-failure
```

For a manual CMake or Docker build from Git, first run `git submodule update --init`.

### System libraries

Install the development packages listed in [debian/control](../debian/control).
CMake discovers OpenSSL, curl, zlib and libarchive with its package finders.
It uses pkg-config to locate libgit2 and Tcl 9.0. To stage an install:

```sh
cmake -S . -B build/system -DUSE_SYSTEM_LIBS=ON -DBUILD_TESTING=OFF -DCMAKE_INSTALL_PREFIX=/usr
cmake --build build/system --parallel
DESTDIR="$PWD/build/stage" cmake --install build/system
build/stage/usr/bin/ttrek version
```

When building through the project's `ttrek.json`, run `ttrek use-flags add +static`
before installation so the dependency recipes produce static archives. Then run `ttrek install` using the public registry.
Both CMake modes install the executable into `bin` beneath the chosen prefix.

See [development](development.md) for implementation notes and test coverage,
and [releases](releases.md) for platform binaries and upload instructions.
