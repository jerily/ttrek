# SPDX-License-Identifier: BSD-3-Clause
# Load the module from this build even when the same version is already installed.
lassign $argv module suite
load $module Satdepsolver
package require -exact satdepsolver-tcl 0.1.4
set argv [list [file dirname $module]]
source $suite
