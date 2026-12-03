/**
 * Copyright Jerily LTD. All Rights Reserved.
 * SPDX-FileCopyrightText: 2024 Neofytos Dimitriou (neo@jerily.cy)
 * SPDX-License-Identifier: MIT.
 */

#ifndef TTREK_COMMON_H
#define TTREK_COMMON_H

#ifdef __cplusplus
extern "C" {
#endif

#include <tcl.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#ifndef TCL_SIZE_MAX
typedef int Tcl_Size;
# define Tcl_GetSizeIntFromObj Tcl_GetIntFromObj
# define Tcl_NewSizeIntObj Tcl_NewIntObj
# define TCL_SIZE_MAX      INT_MAX
# define TCL_SIZE_MODIFIER ""
#endif

#define XSTR(s) STR(s)
#define STR(s) #s

#define UNUSED(expr) do { (void)(expr); } while (0)

static inline int ttrek_DebugEnabled(void) {
    return getenv("TTREK_DEBUG") != NULL;
}

#ifdef DEBUG
# define DBG(x) x
#ifndef __FUNCTION_NAME__
    #ifdef _WIN32   // WINDOWS
        #define __FUNCTION_NAME__   __FUNCTION__
    #else          // GCC
        #define __FUNCTION_NAME__   __func__
    #endif
#endif
# define DBG2(x) {fprintf(stderr, "%s: ", __FUNCTION_NAME__); x; fprintf(stderr, "\n"); fflush(stderr);}
#else
# define DBG(x)
# define DBG2(x)
#endif

#define SetResult(str) Tcl_ResetResult(interp); \
                     Tcl_SetStringObj(Tcl_GetObjResult(interp), (str), -1)

/*
 * Macros used to cast between pointers and integers (e.g. when storing an int
 * in ClientData), on 64-bit architectures they avoid gcc warning about "cast
 * to/from pointer from/to integer of different size".
 */

#if !defined(INT2PTR) && !defined(PTR2INT)
#   if defined(HAVE_INTPTR_T) || defined(INTPTR_MAX)
#	define INT2PTR(p) ((void *)(intptr_t)(p))
#	define PTR2INT(p) ((int)(intptr_t)(p))
#   else
#	define INT2PTR(p) ((void *)(p))
#	define PTR2INT(p) ((int)(p))
#   endif
#endif

#ifndef TTREK_REGISTRY_BASE_URL
#define TTREK_REGISTRY_BASE_URL "https://ttrek.sh"
#endif

static inline int ttrek_IsLocalEnvironment(void) {
    const char *environment = getenv("ENV");
    return environment != NULL && strcmp(environment, "LOCAL") == 0;
}
#define REGISTRY_URL           (ttrek_IsLocalEnvironment() ? "http://localhost:8080/registry" : TTREK_REGISTRY_BASE_URL "/registry")
typedef struct {
    Tcl_Obj *project_home_dir_ptr;
    Tcl_Obj *project_venv_dir_ptr;
    Tcl_Obj *project_install_dir_ptr;
} ttrek_environment_t;

int ttrek_WriteChars(Tcl_Interp *interp, Tcl_Obj *path_ptr, Tcl_Obj *contents_ptr, int permissions);
int ttrek_ExecuteCommand(Tcl_Interp *interp, Tcl_Size argc, const char *argv[], Tcl_Obj *resultObj);
int ttrek_ActivateShell(Tcl_Interp *interp, ttrek_environment_t *state,
                        const char *bash_script, const char *zsh_script);
const char *ttrek_ReleaseTarget(void);
void ttrek_EnvironmentStateFree(void);
void ttrek_EnvironmentStateSetVenv(ttrek_environment_t *state_ptr);
void ttrek_EnvironmentStateRestore(void);

#ifdef __cplusplus
}
#endif
#endif
