# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek::installation {
    variable keep 0
    variable built 0
}

proc ::ttrek::installation::cleanPath {path} {
    # Shared unpack trees can be read-only. Change only directory permissions,
    # and leave symlink targets alone.
    if {[catch {::ttrek::nativeProcess run [list /bin/sh -c {
        if [ -d "$1" ] && [ ! -L "$1" ]; then
            find "$1" -type d -exec chmod u+w {} + || exit
        fi
        rm -rf -- "$1"
    } ttrek-cleanup $path]} reason]} {puts stderr "warning: could not clean up $path: $reason"}
}

proc ::ttrek::installation::pruneEmptyDirs {} {
    set prefix [file join [::ttrek::stateOp workdir] local]
    if {[catch {::ttrek::nativeProcess run [list find $prefix -depth -mindepth 1 -type d -empty -delete]} reason]} {
        puts stderr "warning: could not prune empty directories under $prefix: $reason"
    }
}

proc ::ttrek::installation::files {root} {
    set prefix [expr {[string length $root] + 1}]
    set directories [list $root]
    set paths {}
    while {[llength $directories]} {
        set dir [lpop directories]
        foreach path [glob -nocomplain -directory $dir *] {
            switch -- [file type $path] {
                directory {lappend directories $path}
                file - link {lappend paths [string range $path $prefix end]}
            }
        }
    }
    return $paths
}

proc ::ttrek::installation::buildScript {name version steps flags local} {
    if {![::ttrek::client::validComponent $name] || ![::ttrek::client::validComponent $version]} {error "Invalid package name or version"}
    set body [::ttrek::recipe::compile $name $version $steps $flags $local 0]
    set path [file join [::ttrek::stateOp workdir] build install-$name-$version.sh]
    set ch [open $path {WRONLY TRUNC CREAT} 0744]
    try {
        fconfigure $ch -encoding utf-8 -translation lf
        puts -nonewline $ch $body
    } finally {close $ch}
    return $path
}

proc ::ttrek::installation::runScript {path current total} {
    try {
        ::ttrek::nativeProcess run [list $path $current $total]
    } on error {message options} {
        puts stderr "error: could not execute install script to completion: $path"
        return -options $options $message
    }
}

proc ::ttrek::installation::installFiles {flags name version recipe current total} {
    variable keep
    variable built
    if {![::ttrek::registries::validLanguages [::ttrek::recipe::field $recipe languages]]} {error "Invalid recipe languages"}
    set venv [::ttrek::stateOp workdir]
    set build [file join $venv build]
    set prefix [file join $venv local]
    set script [buildScript $name $version [::ttrek::recipe::field $recipe install_script] $flags 0]
    set patches [::ttrek::recipe::patches $recipe $name $version]
    dict for {file encoded} $patches {
        file mkdir [file join $build source]
        puts stderr "patch_name: [string range $file [string length patch-$name-$version-] end]"
        set ch [open [file join $build source $file] wb]
        try {puts -nonewline $ch [binary decode base64 $encoded]} finally {close $ch}
    }
    set before [files $prefix]
    runScript $script $current $total
    array set added {}
    foreach file [files $prefix] {set added($file) 1}
    foreach file $before {unset -nocomplain added($file)}
    if {!$keep} {
        foreach dir {source named-source build} {cleanPath [file join $build $dir $name-$version]}
        foreach file [dict keys $patches] {cleanPath [file join $build source $file]}
        set built 1
    }
    return [array names added]
}

proc ::ttrek::installation::project {op flags} {
    set doc [::ttrek::stateRead spec raw]
    set steps [::ttrek::recipe::field [::ttrek::recipe::field $doc build] default]
    set version [::ttrek::recipe::str $doc version unknown]
    if {$op eq "check"} {
        set name [::ttrek::recipe::str $doc name project]
        set external [::ttrek::recipe::field $doc externalDependencies]
        set checks [::ttrek::recipe::checks $name $version $external $steps $flags]
        ::ttrek::recipe::runChecks "_ttrek_missing=0\n$checks"
    } elseif {$steps ne {}} {
        set script [buildScript [::ttrek::recipe::str $doc name unknown] $version $steps $flags 1]
        runScript $script 1 1
    }
}
