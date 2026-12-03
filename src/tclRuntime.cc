// SPDX-License-Identifier: BSD-3-Clause
#include "common.h"
#include <curl/curl.h>
#include <sys/file.h>
#include <unordered_set>
#include <unistd.h>
#include <time.h>
#ifdef __GLIBC__
#include <gnu/libc-version.h>
#endif

#include <cstring>
#include <memory>
#include <string>
#include <sys/utsname.h>

namespace {
// v1 displays its removal plan in the iteration order of the platform's C++
// string set. Keep the same order when Tcl traverses and prints the plan.
int removalOrder(void *, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[]) {
    if (objc != 2) {Tcl_WrongNumArgs(interp, 1, objv, "names"); return TCL_ERROR;}
    Tcl_Size count;
    Tcl_Obj **names;
    if (Tcl_ListObjGetElements(interp, objv[1], &count, &names) != TCL_OK) {return TCL_ERROR;}
    std::unordered_set<std::string> ordered;
    for (Tcl_Size i = 0; i < count; ++i) {ordered.insert(Tcl_GetString(names[i]));}
    Tcl_Obj *result = Tcl_NewListObj(0, nullptr);
    for (const auto &name : ordered) {
        Tcl_ListObjAppendElement(interp, result, Tcl_NewStringObj(name.data(), name.size()));
    }
    Tcl_SetObjResult(interp, result);
    return TCL_OK;
}

// Use the same URL parser as the HTTP transport. Never put credentials in errors.
int registryUrl(void *, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[]) {
    if (objc != 2) { Tcl_WrongNumArgs(interp, 1, objv, "url"); return TCL_ERROR; }
    std::unique_ptr<CURLU, decltype(&curl_url_cleanup)> url(curl_url(), curl_url_cleanup);
    if (!url || curl_url_set(url.get(), CURLUPART_URL, Tcl_GetString(objv[1]), CURLU_DISALLOW_USER) != CURLUE_OK) {
        Tcl_SetObjResult(interp, Tcl_NewStringObj("Invalid registry URL; use an HTTP(S) API URL without embedded credentials", -1));
        return TCL_ERROR;
    }
    Tcl_Obj *parts = Tcl_NewListObj(0, nullptr);
    Tcl_SetObjResult(interp, parts);
    for (auto part : {CURLUPART_SCHEME, CURLUPART_URL}) {
        char *value = nullptr;
        if (curl_url_get(url.get(), part, &value, 0) != CURLUE_OK) {
            Tcl_SetObjResult(interp, Tcl_NewStringObj("Invalid registry URL", -1));
            return TCL_ERROR;
        }
        Tcl_ListObjAppendElement(interp, parts, Tcl_NewStringObj(value, -1));
        curl_free(value);
    }
    return TCL_OK;
}

int lockChannel(void *, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[]) {
    if (objc != 2) { Tcl_WrongNumArgs(interp, 1, objv, "channel"); return TCL_ERROR; }
    Tcl_Channel ch = Tcl_GetChannel(interp, Tcl_GetString(objv[1]), nullptr);
    void *fd;
    if (!ch || Tcl_GetChannelHandle(ch, TCL_WRITABLE, &fd) != TCL_OK) { return TCL_ERROR; }
    return flock(static_cast<int>(reinterpret_cast<intptr_t>(fd)), LOCK_EX | LOCK_NB) ? TCL_ERROR : TCL_OK;
}
int isTerminal(void *, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[]) {
    if (objc != 1) { Tcl_WrongNumArgs(interp, 1, objv, ""); return TCL_ERROR; }
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(isatty(STDOUT_FILENO)));
    return TCL_OK;
}
int hostInfo(void *, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[]) {
    if (objc != 1) {Tcl_WrongNumArgs(interp, 1, objv, ""); return TCL_ERROR;}
    auto *fields = Tcl_NewDictObj();
#ifdef __linux__
    struct utsname u;
    if (uname(&u) == 0) {
        Tcl_DictObjPut(nullptr, fields, Tcl_NewStringObj("release", -1), Tcl_NewStringObj(u.release, -1));
        Tcl_DictObjPut(nullptr, fields, Tcl_NewStringObj("version", -1), Tcl_NewStringObj(u.version, -1));
        Tcl_DictObjPut(nullptr, fields, Tcl_NewStringObj("machine", -1), Tcl_NewStringObj(u.machine, -1));
    }
    struct timespec ts{};
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
        Tcl_DictObjPut(nullptr, fields, Tcl_NewStringObj("monotonic", -1),
            Tcl_NewByteArrayObj(reinterpret_cast<unsigned char *>(&ts), sizeof(ts)));
    }
#endif
#ifdef __GLIBC__
    Tcl_DictObjPut(nullptr, fields, Tcl_NewStringObj("glibc", -1), Tcl_NewStringObj(gnu_get_libc_version(), -1));
#endif
    Tcl_SetObjResult(interp, fields);
    return TCL_OK;
}

}
extern "C" int TtrekRelease_Init(Tcl_Interp *interp);
extern "C" int TtrekSources_Init(Tcl_Interp *interp);
extern "C" int TtrekProcess_Init(Tcl_Interp *interp);

extern "C" int TtrekRuntime_Init(Tcl_Interp *interp) {
    Tcl_CreateObjCommand2(interp, "::ttrek::hostInfo", hostInfo, nullptr, nullptr);
    Tcl_SetVar(interp, "::ttrek::registryRoot", REGISTRY_URL, TCL_GLOBAL_ONLY);
    Tcl_CreateObjCommand2(interp, "::ttrek::lockChannel", lockChannel, nullptr, nullptr);
    Tcl_CreateObjCommand2(interp, "::ttrek::parseRegistryUrl", registryUrl, nullptr, nullptr);
    Tcl_CreateObjCommand2(interp, "::ttrek::removalOrder", removalOrder, nullptr, nullptr);
    Tcl_CreateObjCommand2(interp, "::ttrek::isTerminal", isTerminal, nullptr, nullptr);
    Tcl_SetVar(interp, "::ttrek::buildVersion", XSTR(PROJECT_VERSION), TCL_GLOBAL_ONLY);
    const char *target = ttrek_ReleaseTarget();
    Tcl_SetVar(interp, "::ttrek::releaseTarget", target ? target : "unknown", TCL_GLOBAL_ONLY);
#ifdef DEBUG
    const char *debug = "on";
#else
    const char *debug = "off";
#endif
    Tcl_SetVar(interp, "::ttrek::debugBuild", debug, TCL_GLOBAL_ONLY);
    if (TtrekProcess_Init(interp) != TCL_OK) { return TCL_ERROR; }
    if (TtrekSources_Init(interp) != TCL_OK) { return TCL_ERROR; }
    return TtrekRelease_Init(interp);
}
