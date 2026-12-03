/**
 * Copyright Jerily LTD. All Rights Reserved.
 * SPDX-FileCopyrightText: 2024 Neofytos Dimitriou (neo@jerily.cy)
 * SPDX-License-Identifier: MIT.
 */

#include "common.h"
#include <unistd.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <sys/file.h>
#include <time.h>


static struct {
    Tcl_Obj *ld_library_path;
    Tcl_Obj *path;
    Tcl_Obj *project_home;
    Tcl_Obj *project_install_dir;
    Tcl_DString cwd;
    int cwd_initialized;
    int initialized;
} env_state = {
    .initialized = 0
};

static void ttrek_EnvironmentStateInit(void) {
    if (!env_state.initialized) {

        const char *env_var;

        env_var = getenv("LD_LIBRARY_PATH");
        if (env_var == NULL) {
            env_state.ld_library_path = NULL;
        } else {
            env_state.ld_library_path = Tcl_NewStringObj(env_var, -1);
            Tcl_IncrRefCount(env_state.ld_library_path);
        }

        env_var = getenv("PATH");
        if (env_var == NULL) {
            env_state.path = NULL;
        } else {
            env_state.path = Tcl_NewStringObj(env_var, -1);
            Tcl_IncrRefCount(env_state.path);
        }

        env_var = getenv("PROJECT_HOME");
        if (env_var == NULL) {
            env_state.project_home = NULL;
        } else {
            env_state.project_home = Tcl_NewStringObj(env_var, -1);
            Tcl_IncrRefCount(env_state.project_home);
        }

        env_state.cwd_initialized = (Tcl_GetCwd(NULL, &env_state.cwd) != NULL);
        env_var = getenv("PROJECT_INSTALL_DIR");
        env_state.project_install_dir = env_var ? Tcl_NewStringObj(env_var, -1) : NULL;
        if (env_state.project_install_dir) { Tcl_IncrRefCount(env_state.project_install_dir); }

        env_state.initialized = 1;

    }
}

void ttrek_EnvironmentStateFree(void) {
    if (env_state.initialized) {
        if (env_state.ld_library_path != NULL) {
            Tcl_DecrRefCount(env_state.ld_library_path);
        }
        if (env_state.path != NULL) {
            Tcl_DecrRefCount(env_state.path);
        }
        if (env_state.project_home != NULL) {
            Tcl_DecrRefCount(env_state.project_home);
        }
        if (env_state.project_install_dir != NULL) {
            Tcl_DecrRefCount(env_state.project_install_dir);
        }
        if (env_state.cwd_initialized) {
            Tcl_DStringFree(&env_state.cwd);
        }
        env_state.initialized = 0;
    }
}

void ttrek_EnvironmentStateSetVenv(ttrek_environment_t *state_ptr) {

    ttrek_EnvironmentStateInit();

    Tcl_Obj *env_var;

    env_var = Tcl_ObjPrintf("%s/lib", Tcl_GetString(state_ptr->project_install_dir_ptr));
    DBG2(fprintf(stderr, "setenv: %s = [%s]", "LD_LIBRARY_PATH", Tcl_GetString(env_var)));
    setenv("LD_LIBRARY_PATH", Tcl_GetString(env_var), 1);
    Tcl_BounceRefCount(env_var);

    DBG2(fprintf(stderr, "setenv: %s = [%s]", "PROJECT_HOME", Tcl_GetString(state_ptr->project_home_dir_ptr)));
    setenv("PROJECT_HOME", Tcl_GetString(state_ptr->project_home_dir_ptr), 1);
    setenv("PROJECT_INSTALL_DIR", Tcl_GetString(state_ptr->project_install_dir_ptr), 1);

    if (env_state.path == NULL) {
        env_var = Tcl_ObjPrintf("%s/bin", Tcl_GetString(state_ptr->project_install_dir_ptr));
    } else {
        env_var = Tcl_ObjPrintf("%s/bin:%s", Tcl_GetString(state_ptr->project_install_dir_ptr),
            Tcl_GetString(env_state.path));
    }
    DBG2(fprintf(stderr, "setenv: %s = [%s]", "PATH", Tcl_GetString(env_var)));
    setenv("PATH", Tcl_GetString(env_var), 1);
    Tcl_BounceRefCount(env_var);

    DBG2(fprintf(stderr, "cd: [%s]", Tcl_GetString(state_ptr->project_install_dir_ptr)));
    Tcl_Chdir(Tcl_GetString(state_ptr->project_install_dir_ptr));

}

void ttrek_EnvironmentStateRestore(void) {

    if (env_state.ld_library_path == NULL) {
        unsetenv("LD_LIBRARY_PATH");
        DBG2(fprintf(stderr, "unsetenv: %s", "LD_LIBRARY_PATH"));
    } else {
        DBG2(fprintf(stderr, "setenv: %s = [%s]", "LD_LIBRARY_PATH", Tcl_GetString(env_state.ld_library_path)));
        setenv("LD_LIBRARY_PATH", Tcl_GetString(env_state.ld_library_path), 1);
    }

    if (env_state.path == NULL) {
        unsetenv("PATH");
        DBG2(fprintf(stderr, "unsetenv: %s", "PATH"));
    } else {
        DBG2(fprintf(stderr, "setenv: %s = [%s]", "PATH", Tcl_GetString(env_state.path)));
        setenv("PATH", Tcl_GetString(env_state.path), 1);
    }

    if (env_state.project_home == NULL) {
        unsetenv("PROJECT_HOME");
        DBG2(fprintf(stderr, "unsetenv: %s", "PROJECT_HOME"));
    } else {
        DBG2(fprintf(stderr, "setenv: %s = [%s]", "PROJECT_HOME", Tcl_GetString(env_state.project_home)));
        setenv("PROJECT_HOME", Tcl_GetString(env_state.project_home), 1);
    }

    if (env_state.project_install_dir == NULL) {
        unsetenv("PROJECT_INSTALL_DIR");
    } else {
        setenv("PROJECT_INSTALL_DIR", Tcl_GetString(env_state.project_install_dir), 1);
    }

    if (env_state.cwd_initialized) {
        DBG2(fprintf(stderr, "cd: [%s]", Tcl_DStringValue(&env_state.cwd)));
        Tcl_Chdir(Tcl_DStringValue(&env_state.cwd));
    } else {
        DBG2(fprintf(stderr, "cd: <there is no known directory>"));
    }

}

int ttrek_WriteChars(Tcl_Interp *interp, Tcl_Obj *path_ptr, Tcl_Obj *contents_ptr, int permissions) {
    Tcl_Channel chan = Tcl_OpenFileChannel(interp, Tcl_GetString(path_ptr), "w", permissions);
    if (!chan) {
        fprintf(stderr, "error: could not open %s\n", Tcl_GetString(path_ptr));
        return TCL_ERROR;
    }
    if (Tcl_SetChannelOption(interp, chan, "-encoding", "utf-8") != TCL_OK ||
        Tcl_WriteObj(chan, contents_ptr) < 0) {
        Tcl_Close(NULL, chan);
        return TCL_ERROR;
    }
    return Tcl_Close(interp, chan);
}

int ttrek_ExecuteCommand(Tcl_Interp *interp, Tcl_Size argc, const char *argv[], Tcl_Obj *resultObj) {
    void *handle;
    int rc;
    Tcl_ResetResult(interp);
    Tcl_Channel chan = Tcl_OpenCommandChannel(interp, argc, argv, TCL_STDOUT);
    if (!chan) {
        SetResult("could not open command channel");
        return TCL_ERROR;
    }
    if (Tcl_GetChannelHandle(chan, TCL_READABLE, &handle) != TCL_OK) {
        SetResult("could not get channel handle");
        return TCL_ERROR;
    }

    // sleep for 100ms
    struct timespec ts;
    ts.tv_sec = 0;
    ts.tv_nsec = 100000000;

    if (resultObj != NULL) {
        while (!Tcl_Eof(chan)) {
            if (Tcl_ReadChars(chan, resultObj, -1, 0) < 0) {
                goto read_error;
            }
            nanosleep(&ts, NULL);
        }
        goto wait;
    }

    // make "chan" non-blocking
    Tcl_SetChannelOption(interp, chan, "-blocking", "0");
    Tcl_SetChannelOption(interp, chan, "-buffering", "none");
    Tcl_SetChannelOption(interp, chan, "-translation", "binary");

    char buffer[8192];
    while (!Tcl_Eof(chan)) {
        Tcl_Size bytes_read = Tcl_Read(chan, buffer, sizeof(buffer));
        if (bytes_read < 0) {
            goto read_error;
        }
        if (bytes_read > 0) {
            fwrite(buffer, 1, bytes_read, stdout);
            fflush(stdout);
            continue;
        }
        nanosleep(&ts, NULL);
    }

    // make "chan" blocking to properly detect a possible runtime error
    // during Tcl_Close();
    Tcl_SetChannelOption(interp, chan, "-blocking", "1");

wait:
    rc = Tcl_Close(interp, chan);

    // If we were called in a mode where we show the output of a command,
    // try to show the exact reason why the command failed.
    if (rc != TCL_OK && resultObj == NULL) {
        fprintf(stderr, "Interp result: %s\n", Tcl_GetString(Tcl_GetObjResult(interp)));
        Tcl_Obj *options = Tcl_GetReturnOptions(interp, rc);
        Tcl_Obj *key = Tcl_NewStringObj("-errorcode", -1);
        Tcl_IncrRefCount(key);
        Tcl_Obj *errorCode;
        Tcl_DictObjGet(NULL, options, key, &errorCode);
        Tcl_DecrRefCount(key);
        fprintf(stderr, "Exit status: %s\n", Tcl_GetString(errorCode));
        Tcl_DecrRefCount(options);
    }

    if (resultObj != NULL) {
        Tcl_Size len;
        char *str;
        // If the process produced anything on stderr, it will have been
        // returned in the interpreter result.  It needs to be appended to
        // the result string.
        str = Tcl_GetStringFromObj(Tcl_GetObjResult(interp), &len);
        Tcl_AppendToObj(resultObj, str, len);
        // If the last character of the result is a newline, then remove
        // the newline character.
        str = Tcl_GetStringFromObj(resultObj, &len);
        if (len > 0 && str[len - 1] == '\n') {
            Tcl_SetObjLength(resultObj, len - 1);
        }
    }

    return rc;

read_error:
    Tcl_ResetResult(interp);
    Tcl_AppendResult(interp, "error reading output from command: ",
        Tcl_PosixError(interp), (char *) NULL);
    return TCL_ERROR;
}
