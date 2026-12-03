// SPDX-License-Identifier: BSD-3-Clause
#include "common.h"
#include <vector>

namespace {
int process(void *, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[]) {
    static const char *const operations[] = {"activate", "execute", "run", nullptr};
    enum Operation {Activate, Execute, Run};
    static const Tcl_Size arity[] = {7, 6, 3};
    static const char *const signature[] = {"home workdir prefix bashScript zshScript", "home workdir prefix argv", "argv"};
    int op;
    if (objc < 2) {Tcl_WrongNumArgs(interp, 1, objv, "operation ?args?"); return TCL_ERROR;}
    if (Tcl_GetIndexFromObj(interp, objv[1], operations, "operation", TCL_EXACT, &op) != TCL_OK) {
        return TCL_ERROR;
    }
    if (objc != arity[op]) {Tcl_WrongNumArgs(interp, 2, objv, signature[op]); return TCL_ERROR;}
    ttrek_environment_t state{};
    if (op != Run) {state = {objv[2], objv[3], objv[4]};}
    if (op == Activate) {return ttrek_ActivateShell(interp, &state, Tcl_GetString(objv[5]), Tcl_GetString(objv[6]));}
    Tcl_Size argc;
    Tcl_Obj **args;
    if (Tcl_ListObjGetElements(interp, objv[objc - 1], &argc, &args) != TCL_OK) {return TCL_ERROR;}
    if (argc == 0) {
        Tcl_SetObjResult(interp, Tcl_NewStringObj("no command to execute", -1));
        return TCL_ERROR;
    }
    std::vector<const char *> argv;
    for (Tcl_Size i = 0; i < argc; ++i) {argv.push_back(Tcl_GetString(args[i]));}
    argv.push_back(nullptr);
    if (op == Execute) {ttrek_EnvironmentStateSetVenv(&state);}
    int status = ttrek_ExecuteCommand(interp, argc, argv.data(), nullptr);
    if (op == Execute) {ttrek_EnvironmentStateRestore();}
    return status;
}
}

extern "C" int TtrekProcess_Init(Tcl_Interp *interp) {
    Tcl_CreateObjCommand2(interp, "::ttrek::nativeProcess", process, nullptr, nullptr);
    return TCL_OK;
}
