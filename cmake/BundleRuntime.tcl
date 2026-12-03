# SPDX-License-Identifier: BSD-3-Clause
# Use the matching interpreter so both disk and zipfs Tcl installations work.
lassign $argv appDir outputFile patchLevel
package require -exact Tcl $patchLevel
set staging [file join [file dirname $outputFile] runtime-bundle]
file mkdir $staging
try {
    file copy -force [info library] [file join $staging tcl_library]
    set licenses [file join $staging licenses]
    file mkdir $licenses
    set vendors [file join [file dirname $appDir] vendor]
    file copy [file join [file dirname $appDir] LICENSE] [file join $licenses ttrek.txt]
    file copy [file join $vendors satdepsolver-tcl licenses] [file join $licenses solver-notices]
    foreach package {satdepsolver-tcl tarchive tgit2 thashlib tjson trequests} {
        file copy [file join $vendors $package LICENSE] [file join $licenses ${package}.txt]
    }
    # The embedded JSON implementation carries its own MIT attribution.
    set input [open [file join $vendors tjson src cJSON cJSON.h]]
    try {set header [read $input]} finally {close $input}
    set text [string trim [string range $header 2 [expr {[string first "*/" $header] - 1}]]]
    set notice [open [file join $licenses tjson-cjson.txt] w]
    puts $notice $text
    close $notice
    set app [file join $staging ttrek]
    file mkdir $app
    set root [file dirname $appDir]
    foreach path [glob -directory [file join $root docs] help_*.txt] {file copy $path $app}
    foreach name {activate.sh activate.zsh script_package.sh script_header.sh install_common_static.sh install_common_dynamic.sh check_dependencies.sh} {
        file copy [file join $root src $name] $app
    }
    set sources [lsort [glob -tails -directory $appDir *.tcl]]
    set main [lsearch -exact $sources main.tcl]
    if {$main < 0} {error "Tcl application is missing main.tcl"}
    set sources [lreplace $sources $main $main]
    lappend sources main.tcl
    set bootstrap {package require -exact tarchive 0.1.0
package require -exact thashlib 0.1.2
package require -exact tgit2 0.3.0
package require -exact tjson 1.0.30
package require -exact trequests 1.3.0
package require -exact satdepsolver-tcl 0.1.4
}
    foreach module $sources {
        file copy [file join $appDir $module] [file join $app $module]
        append bootstrap [list source [file join //zipfs:/app/ttrek $module]] \n
    }
    set loader [open [file join $app bootstrap.tcl] w]
    puts -nonewline $loader $bootstrap
    close $loader

    # Place the generated archive outside the directory being archived.
    set zipFile ${staging}.zip
    zipfs mkzip $zipFile $staging $staging
    set input [open $zipFile rb]
    set output [open ${outputFile}.tmp w]
    puts $output {#include <stddef.h>}
    puts $output "const unsigned char ttrek_runtime_archive\[\] = \{"
    while {[set bytes [read $input 32]] ne {}} {
        puts $output [regsub -all {..} [binary encode hex $bytes] {0x&,}]
    }
    puts $output "\};"
    puts $output {const size_t ttrek_runtime_archive_size = sizeof(ttrek_runtime_archive);}
    close $input
    close $output
    file rename -force ${outputFile}.tmp $outputFile
} finally {
    file delete -force $staging
    file delete -force ${staging}.zip
}
