#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>
#include <sys/stat.h>
#include <unistd.h>
#include "common.h"
#include "../vendor/thashlib/src/library.h"

extern "C" const char *ttrek_ReleaseTarget(void) {
#if defined(__APPLE__) && defined(__aarch64__)
    return "macos-arm64";
#elif defined(__APPLE__) && defined(__x86_64__)
    return "macos-x86_64";
#elif defined(__linux__) && defined(__aarch64__) && defined(__GLIBC__)
    return "linux-arm64-glibc";
#elif defined(__linux__) && defined(__x86_64__) && defined(__GLIBC__)
    return "linux-amd64-glibc";
#elif defined(__linux__) && defined(__aarch64__)
    return "linux-arm64-musl";
#elif defined(__linux__) && defined(__x86_64__)
    return "linux-amd64-musl";
#else
    return nullptr;
#endif
}

namespace {
namespace fs = std::filesystem;
struct Release {
    std::string version, url, sha256;
};

// Write through a channel attached to the already-open temporary file. The
// executable is hashed and checked using that same descriptor before renaming.
void receiveRelease(Tcl_Interp *interp, const Release &release, FILE *file) {
    int duplicateFd = dup(fileno(file));
    if (duplicateFd < 0) { throw std::runtime_error("Cannot open temporary executable"); }
    Tcl_Channel sink = Tcl_MakeFileChannel(reinterpret_cast<void *>(static_cast<intptr_t>(duplicateFd)),
                                          TCL_READABLE | TCL_WRITABLE);
    if (!sink) {
        close(duplicateFd);
        throw std::runtime_error("Cannot open temporary executable");
    }
    Tcl_RegisterChannel(interp, sink);
    int status = Tcl_SetChannelOption(interp, sink, "-translation", "binary");
    if (status == TCL_OK) {
        Tcl_Obj *args[] = {Tcl_NewStringObj("::ttrek::releaseDownload", -1),
            Tcl_NewStringObj(release.url.data(), release.url.size()), Tcl_NewStringObj(Tcl_GetChannelName(sink), -1)};
        for (auto *arg : args) { Tcl_IncrRefCount(arg); }
        status = Tcl_EvalObjv(interp, 3, args, TCL_EVAL_GLOBAL);
        for (auto *arg : args) { Tcl_DecrRefCount(arg); }
    }
    struct stat downloaded{};
    if (status != TCL_OK || Tcl_Flush(sink) != TCL_OK || fstat(fileno(file), &downloaded) ||
        downloaded.st_size <= 0 || downloaded.st_size > 128 * 1024 * 1024 || Tcl_Seek(sink, 0, SEEK_SET) != 0) {
        Tcl_UnregisterChannel(interp, sink);
        throw std::runtime_error("Release download failed; existing executable preserved");
    }
    int hashStatus = Thashlib_DigestChannel(interp, sink, "SHA256", 1);
    bool matches = hashStatus == TCL_OK && release.sha256 == Tcl_GetStringResult(interp);
    int closeStatus = Tcl_UnregisterChannel(interp, sink);
    if (hashStatus != TCL_OK || closeStatus != TCL_OK) { throw std::runtime_error("Cannot verify release checksum"); }
    if (!matches) { throw std::runtime_error("Release checksum mismatch; existing executable preserved"); }
}

void install(Tcl_Interp *interp, const Release &release) {
    const char *name = Tcl_GetNameOfExecutable();
    if (!name) { throw std::runtime_error("Cannot locate the running executable"); }
    const auto executable = fs::canonical(name);
    struct stat original{};
    if (stat(executable.c_str(), &original) || !S_ISREG(original.st_mode) ||
        (original.st_mode & (S_ISUID | S_ISGID))) {
        throw std::runtime_error("Cannot replace this executable");
    }
    std::string pattern = (executable.parent_path() / ".ttrek-update-XXXXXX").string();
    std::vector<char> temporary(pattern.begin(), pattern.end());
    temporary.push_back('\0');
    int fd = mkstemp(temporary.data());
    if (fd < 0) { throw std::runtime_error("Cannot write beside the executable; check installation directory permissions"); }
    struct Cleanup {
        const char *path;
        ~Cleanup() { unlink(path); }
    } cleanup{temporary.data()};
    FILE *opened = fdopen(fd, "w+b");
    if (!opened) { close(fd); throw std::runtime_error("Cannot open temporary executable"); }
    std::unique_ptr<FILE, decltype(&std::fclose)> file(opened, std::fclose);
    receiveRelease(interp, release, file.get());
    if (std::fflush(file.get()) || fchmod(fd, original.st_mode & 0777) || fsync(fd)) {
        throw std::runtime_error("Cannot finish writing the release");
    }
    if (std::fclose(file.release())) { throw std::runtime_error("Cannot close the release file"); }
    // Check that the downloaded program runs on this host and reports the advertised version.
    const char *arguments[] = {temporary.data(), "self-update", "-version", "2>@1"};
    Tcl_Obj *output = Tcl_NewObj();
    Tcl_IncrRefCount(output);
    int status = ttrek_ExecuteCommand(interp, 4, arguments, output);
    std::string reported = Tcl_GetString(output);
    Tcl_DecrRefCount(output);
    if (status != TCL_OK || reported != release.version) {
        throw std::runtime_error("Downloaded executable failed its version check; existing executable preserved");
    }
    struct stat current{};
    if (stat(executable.c_str(), &current) || current.st_dev != original.st_dev || current.st_ino != original.st_ino) {
        throw std::runtime_error("Executable changed during download; retry self-update");
    }
    fs::rename(temporary.data(), executable);
    std::printf("Updated ttrek to %s at %s\n", release.version.c_str(), executable.c_str());
}
}

namespace {
int releaseCommand(void *, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[]) try {
    if (objc == 2 && std::strcmp(Tcl_GetString(objv[1]), "interactive") == 0) {
        Tcl_SetObjResult(interp, Tcl_NewBooleanObj(isatty(STDERR_FILENO)));
        return TCL_OK;
    }
    if (objc == 5 && std::strcmp(Tcl_GetString(objv[1]), "install") == 0) {
        install(interp, {Tcl_GetString(objv[2]), Tcl_GetString(objv[3]), Tcl_GetString(objv[4])});
        Tcl_ResetResult(interp);
        return TCL_OK;
    }
    Tcl_WrongNumArgs(interp, 1, objv, "install version url sha256|interactive");
    return TCL_ERROR;
} catch (const std::exception &e) {
    Tcl_SetObjResult(interp, Tcl_NewStringObj(e.what(), -1));
    return TCL_ERROR;
}
}

extern "C" int TtrekRelease_Init(Tcl_Interp *interp) {
#ifdef TTREK_TEST_RELEASES
    Tcl_SetVar(interp, "::ttrek::testReleases", "1", TCL_GLOBAL_ONLY);
#else
    Tcl_SetVar(interp, "::ttrek::testReleases", "0", TCL_GLOBAL_ONLY);
#endif
    Tcl_CreateObjCommand2(interp, "::ttrek::release", releaseCommand, nullptr, nullptr);
    return TCL_OK;
}
