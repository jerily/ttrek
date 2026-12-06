# SPDX-License-Identifier: BSD-3-Clause

# v1 visits a string set while it grows. New entries can change the next
# member in the native order. Resume after the current package in that case.
proc ::ttrek::installation::expandRemovals {namesVar graph stillRequired} {
    upvar 1 $namesVar names
    set order [::ttrek::removalOrder [dict keys $names]]
    set original [llength $order]
    for {set i 0} {$i < [llength $order]} {incr i} {
        set name [lindex $order $i]
        set grew 0
        foreach child [dict getdef $graph $name {}] {
            if {![dict exists $names $child] && ![dict size [dict getdef $stillRequired $child {}]]} {
                dict set names $child 1
                set grew 1
            }
        }
        if {$grew} {
            set order [::ttrek::removalOrder [dict keys $names]]
            set i [lsearch -exact $order $name]
        }
    }
    return [expr {[dict size $names] > $original}]
}

# The installed manifest records reverse edges for every installed package.
# The lockfile supplies forward edges when autoremove searches for new orphans.
proc ::ttrek::installation::removals {targets autoremove spec lock manifest} {
    set reverse {}
    dict for {name node} $manifest {
        if {$name eq "useFlags"} continue
        set fields [lindex $node 1]
        foreach dependency [dict keys [lindex [dict getdef $fields requires {}] 1]] {
            dict set reverse $dependency $name 1
        }
    }
    set sections {}
    foreach section {dependencies devDependencies} {
        set entries [::ttrek::resolver::value [dict getdef $spec $section {object {}}] object "$section must be an object"]
        dict for {name dep} $entries {
            if {[dict exists $sections $name]} {
                error "package $name is listed in both dependencies and devDependencies; keep it in only one section"
            }
            dict set sections $name $dep
        }
    }
    ::ttrek::resolver::flagValues $spec iuse
    set direct [::ttrek::resolver::activeRequirements $sections [::ttrek::resolver::globalFlags $manifest]]
    set removed {}
    foreach name $targets {dict set removed $name 1}
    set parents {}
    dict for {name users} $reverse {dict set parents $name [::ttrek::removalOrder [dict keys $users]]}
    while {[expandRemovals removed $parents {}]} {}

    if {$autoremove} {
        set forward {}
        dict for {name node} [lindex [dict getdef $lock packages {}] 1] {
            set fields [lindex $node 1]
            set children [dict keys [lindex [dict getdef $fields requires {}] 1]]
            dict set forward $name [::ttrek::removalOrder $children]
        }
        while {1} {
            foreach name [dict keys $removed] {
                foreach dep [dict getdef $forward $name {}] {
                    if {![dict exists $direct $dep] && [dict exists $reverse $dep $name]} {
                        dict unset reverse $dep $name
                    }
                }
            }
            if {![expandRemovals removed $forward $reverse]} break
        }
    }
    return [::ttrek::removalOrder [dict keys $removed]]
}

proc ::ttrek::uninstall {args} {
    beforeRead
    set yes 0
    set autoremove 0
    set remainder {}
    for {set i 0} {$i < [llength $args]} {incr i} {
        set word [lindex $args $i]
        if {$word eq "-y"} {
            set yes 1
        } elseif {[string length $word] > 1 && [string first $word -autoremove] == 0} {
            set autoremove 1
        } elseif {[string length $word] > 1 && [string first $word -strategy] == 0} {
            if {[incr i] == [llength $args]} {error "\"$word\" option requires an additional argument"}
            # The v1 option is accepted and has no effect on removals.
        } else {
            lappend remainder $word
        }
    }
    lassign [installation::modeArguments $remainder 0] mode targets
    state $mode 1 {
        snapshot::ensure
        stateOp begin
        if {![llength $targets]} {puts stderr "error: missing package names"; error ""}
        set names [installation::removals $targets $autoremove [lindex [stateRead spec] 1] \
            [lindex [stateRead lock] 1] [lindex [stateRead manifest] 1]]
        puts "The following packages will be uninstalled:"
        foreach name $names {puts $name}
        if {!$yes} {
            puts -nonewline {Do you want to proceed? [y/N] }
            flush stdout
            set yes [expr {[gets stdin answer] >= 0 && $answer eq "y"}]
        }
        if {$yes} {
            stateOp checkRemovalFiles $names
            foreach name $names {stateOp removePackage $name}
            stateOp save
            snapshot::amend
            installation::pruneEmptyDirs
        }
        stateOp clearDirty
    }
    afterRead
}
