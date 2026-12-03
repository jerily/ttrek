// SPDX-License-Identifier: BSD-3-Clause
#include "common.h"

namespace {
// FSOpenFileChannel treats names beginning with '|' as ordinary file names.
int openDownload(void *, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[]) {
    if (objc != 2) { Tcl_WrongNumArgs(interp, 1, objv, "filename"); return TCL_ERROR; }
    auto channel = Tcl_FSOpenFileChannel(interp, objv[1], "wb", 0644);
    if (!channel) {
        Tcl_SetObjResult(interp, Tcl_ObjPrintf("unable to open output file for writing: \"%s\" (%s[%d] - %s)",
            Tcl_GetString(objv[1]), Tcl_ErrnoId(), Tcl_GetErrno(), Tcl_ErrnoMsg(Tcl_GetErrno())));
        return TCL_ERROR;
    }
    Tcl_RegisterChannel(interp, channel);
    Tcl_SetObjResult(interp, Tcl_NewStringObj(Tcl_GetChannelName(channel), -1));
    return TCL_OK;
}

// Tcl's "file rename" puts a source inside an existing target directory.
// Clone needs the two exact sibling paths to publish the staging tree atomically.
int renameEntry(void *, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[]) {
    if (objc != 3) { Tcl_WrongNumArgs(interp, 1, objv, "source destination"); return TCL_ERROR; }
    if (Tcl_FSRenameFile(objv[1], objv[2]) != 0) {
        Tcl_SetObjResult(interp, Tcl_ObjPrintf("Cannot move %s to %s: %s",
            Tcl_GetString(objv[1]), Tcl_GetString(objv[2]), Tcl_PosixError(interp)));
        return TCL_ERROR;
    }
    return TCL_OK;
}
}

extern "C" int TtrekSources_Init(Tcl_Interp *interp) {
    Tcl_CreateObjCommand2(interp, "::ttrek::openDownload", openDownload, nullptr, nullptr);
    Tcl_CreateObjCommand2(interp, "::ttrek::renameEntry", renameEntry, nullptr, nullptr);
    return TCL_OK;
}
