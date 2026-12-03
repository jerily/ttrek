/* SPDX-License-Identifier: BSD-3-Clause */
#include <stdio.h>
#include <tcl.h>
#include <curl/curl.h>
#include "common.h"

extern int Satdepsolver_Init(Tcl_Interp *);
extern int Thashlib_Init(Tcl_Interp *);
extern int Tarchive_Init(Tcl_Interp *);
extern int Tgit2_Init(Tcl_Interp *);
extern int Tjson_Init(Tcl_Interp *);
extern int Trequests_Init(Tcl_Interp *);
extern int TtrekRuntime_Init(Tcl_Interp *);
extern const unsigned char ttrek_runtime_archive[];
extern const size_t ttrek_runtime_archive_size;

static int initialize(Tcl_Interp *interp) {
    if (TclZipfs_MountBuffer(interp, ttrek_runtime_archive, ttrek_runtime_archive_size,
            "//zipfs:/app", 0) != TCL_OK) {
        return TCL_ERROR;
    }
    Tcl_SetVar(interp, "tcl_library", "//zipfs:/app/tcl_library", TCL_GLOBAL_ONLY);
    if (Tcl_Init(interp) != TCL_OK ||
        !Tcl_CreateNamespace(interp, "::ttrek", NULL, NULL) ||
        Thashlib_Init(interp) != TCL_OK || Tarchive_Init(interp) != TCL_OK || Tgit2_Init(interp) != TCL_OK ||
        Tjson_Init(interp) != TCL_OK || Trequests_Init(interp) != TCL_OK ||
        Satdepsolver_Init(interp) != TCL_OK || TtrekRuntime_Init(interp) != TCL_OK) {
        return TCL_ERROR;
    }
    return Tcl_EvalFile(interp, "//zipfs:/app/ttrek/bootstrap.tcl");
}

int main(int argc, char *argv[]) {
    Tcl_FindExecutable(argv[0]);
    CURLcode curl_status = curl_global_init(CURL_GLOBAL_ALL);
    Tcl_Interp *interp = Tcl_CreateInterp();
    Tcl_Obj *args = Tcl_NewListObj(0, NULL);
    Tcl_IncrRefCount(args);
    for (int i = 1; i < argc; ++i) {
        Tcl_ListObjAppendElement(interp, args, Tcl_NewStringObj(argv[i], -1));
    }
    Tcl_SetVar2Ex(interp, "argv0", NULL, Tcl_NewStringObj(argv[0], -1), TCL_GLOBAL_ONLY);
    Tcl_SetVar2Ex(interp, "argv", NULL, args, TCL_GLOBAL_ONLY);
    Tcl_SetVar2Ex(interp, "argc", NULL, Tcl_NewIntObj(argc - 1), TCL_GLOBAL_ONLY);

    int status = 1;
    int code = initialize(interp);
    if (code == TCL_OK) {
        Tcl_Obj *command[] = { Tcl_NewStringObj("::ttrek::main", -1), args };
        Tcl_IncrRefCount(command[0]);
        code = Tcl_EvalObjv(interp, 2, command, TCL_EVAL_GLOBAL);
        Tcl_DecrRefCount(command[0]);
    }
    int exit_code;
    if (code == TCL_OK && Tcl_GetIntFromObj(interp, Tcl_GetObjResult(interp), &exit_code) == TCL_OK) {
        status = exit_code;
    } else {
        fprintf(stderr, "error: %s\n", Tcl_GetStringResult(interp));
    }
    Tcl_DecrRefCount(args);
    ttrek_EnvironmentStateFree();
    if (curl_status == CURLE_OK) { curl_global_cleanup(); }
    Tcl_DeleteInterp(interp);
    return status;
}
