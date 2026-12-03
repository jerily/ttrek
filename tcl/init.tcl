# SPDX-License-Identifier: BSD-3-Clause

proc ::ttrek::init {args} {
    set registry {}
    set yes 0
    for {set i 0} {$i < [llength $args]} {incr i} {
        set opt [lindex $args $i]
        if {$opt eq "-y"} {
            set yes 1
        } elseif {$opt eq "-f"} {
            # v1 accepts -f but still requires a fresh project.
            continue
        } elseif {[string length $opt] > 1 && [string first $opt -registry] == 0} {
            if {[incr i] == [llength $args]} {error "-registry requires a directory or API URL"}
            lappend registry -registry [lindex $args $i]
        } elseif {[string length $opt] > 1 && [string first $opt -add-pubreg] == 0} {
            lappend registry -add-pubreg
        } else {
            error "Unexpected init argument"
        }
    }
    reg configure $registry
    initRegistry
    beforeRead
    set directory [pwd]
    foreach path [list ttrek.json [file join $directory ttrek-venv]] {
        if {[file exists $path]} {puts stderr "error: $path already exists"; error ""}
    }
    set name example
    set version 1.0.0
    if {!$yes} {
        puts -nonewline "name: "
        flush stdout
        if {[gets stdin name] < 0} {error ""}
        puts -nonewline "version: "
        flush stdout
        if {[gets stdin version] < 0} {error ""}
    }
    initFiles $directory $name $version
    telemetry::saveId
    state local 0 {
        stateOp skeleton
        snapshot::initialize [stateOp workdir]
    }
    afterRead
}
