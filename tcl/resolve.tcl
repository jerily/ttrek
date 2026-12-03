# SPDX-License-Identifier: BSD-3-Clause

proc ::ttrek::resolver::ordered {selected edges} {
    set pending {}
    set remaining {}
    set dependents {}
    dict for {name version} $selected {
        set dependencies [lsort -unique [dict getdef $edges $name {}]]
        dict set remaining $name [llength $dependencies]
        if {![llength $dependencies]} {lappend pending $name}
        foreach dep $dependencies {dict lappend dependents $dep $name}
    }
    for {set i 0} {$i < [llength $pending]} {incr i} {
        set name [lindex $pending $i]
        foreach parent [lsort [dict getdef $dependents $name {}]] {
            dict incr remaining $parent -1
            if {[dict get $remaining $parent] == 0} {lappend pending $parent}
        }
    }
    # Mutually dependent packages have no topological order. v1 gives
    # unresolved nodes the first rank and uses solver order to break ties.
    if {[llength $pending] != [dict size $selected]} {
        set order {}
        foreach name [dict keys $selected] {
            if {[dict get $remaining $name] || $name eq [lindex $pending 0]} {lappend order $name}
        }
        return [concat $order [lrange $pending 1 end]]
    }
    return $pending
}

proc ::ttrek::resolvePackages {specTyped lockTyped manifestTyped targets strategy favorOthers} {
    if {$strategy ni {favored locked latest}} {error "Invalid strategy: expected latest, favored, or locked"}
    set spec [resolver::value $specTyped object "Invalid project spec or lock JSON"]
    set lock [resolver::value $lockTyped object "Invalid project spec or lock JSON"]
    set manifest [resolver::value $manifestTyped object "Invalid installed manifest JSON"]
    set flags [resolver::globalFlags $manifest]
    resolver::flagValues $spec iuse
    set rootDependencies {}
    foreach field {dependencies devDependencies} {
        set node [dict getdef $spec $field {object {}}]
        set deps [resolver::value $node object "$field must be an object"]
        dict for {name requirement} $deps {
            if {[dict exists $rootDependencies $name]} {
                error "package $name is listed in both dependencies and devDependencies; keep it in only one section"
            }
            dict set rootDependencies $name $requirement
        }
    }
    set roots [resolver::activeRequirements $rootDependencies $flags]
    set requested {}
    foreach target $targets {
        set separator [string first @ $target]
        set name $target
        set range ""
        if {$separator >= 0} {
            set name [string range $target 0 $separator-1]
            set range [string range $target $separator+1 end]
        }
        resolver::validateName $name
        dict set requested $name $range
    }
    if {![llength $targets]} {set requested $roots}
    dict for {name range} $requested {
        if {$range eq "" && [dict exists $roots $name]} {
            dict set requested $name [dict get $roots $name]
        }
    }
    set roots [dict merge $roots $requested]
    set locked {}
    set packages [resolver::value [dict getdef $lock packages {object {}}] object "Invalid lockfile packages"]
    dict for {name package} $packages {
        set fields [resolver::value $package object "Invalid lockfile entry for $name"]
        dict set locked $name [resolver::value [dict getdef $fields version {}] string "Invalid locked version for $name"]
    }

    set requirements {}
    foreach name [lsort [dict keys $roots]] {
        lappend requirements [list $name [dict get $roots $name]]
    }
    dict for {name enabled} $flags {
        lappend requirements [list use:$name [expr {$enabled ? "1.2.3" : "0.0.0"}]]
    }
    set provider [resolver::Provider new $flags $locked $requested $strategy $favorOthers]
    try {
        set solution [::satdepsolver::solve [dict create requirements $requirements] [list $provider candidates]]
    } trap {SATDEPSOLVER UNSAT} {message options} {
        return -options $options [resolver::formatConflict $message]
    } finally {
        $provider destroy
    }
    set selected [dict get $solution selected]
    set edges [dict get $solution dependencies]
    foreach name [dict keys $selected use:*] {
        dict unset selected $name
        dict unset edges $name
    }
    dict create selected $selected dependencies $edges order [resolver::ordered $selected $edges] \
        requested $requested roots $roots
}

# USE settings are represented by two synthetic solver versions.
proc ::ttrek::resolver::formatConflict {message} {
    set lines {}
    foreach line [split $message "\n"] {
        if {[regexp {^(.*?)use:([[:alnum:]_.-]+) (0\.0\.0|1\.2\.3)(.*)$} $line -> prefix flag version rest]} {
            set sign [expr {$version eq "0.0.0" ? "-" : "+"}]
            set rest [string map {installed satisfied versions {USE flags}} $rest]
            set line "${prefix}USE flag ${sign}${flag}$rest"
        }
        lappend lines $line
    }
    return [join $lines "\n"]
}

proc ::ttrek::resolver::installed {fields version prefix} {
    if {[dict getdef $fields version {}] ne [list string $version]} {return 0}
    set files [dict getdef $fields files {}]
    if {[lindex $files 0] ne "array" || ![file isdirectory $prefix]} {return 0}
    foreach node [lindex $files 1] {
        lassign $node type path
        if {$type ne "string" || [file pathtype $path] ne "relative" ||
            ".." in [file split $path] || ![file exists [file join $prefix $path]]} {return 0}
    }
    return 1
}

proc ::ttrek::resolver::buildPlan {solution lock manifest prefix force} {
    set flags [globalFlags $manifest]
    set storedFlags {}
    set dependents {}
    dict for {name node} $manifest {
        if {$name eq "useFlags"} continue
        set fields [lindex $node 1]
        set expected {}
        foreach flag [flagValues $fields iuse] {
            lappend expected [expr {[dict getdef $flags $flag 0] ? "+$flag" : "-$flag"}]
        }
        set saved [flagValues $fields use]
        set complete 1
        foreach {key type} {requires object iuse array use array} {
            if {[lindex [dict getdef $fields $key {}] 0] ne $type} {set complete 0}
        }
        dict set storedFlags $name [expr {$complete && [lsort $expected] eq $saved}]
        foreach child [dict keys [lindex [dict getdef $fields requires {}] 1]] {
            dict lappend dependents $child $name
        }
    }
    set edges {}
    dict for {name node} [lindex [dict getdef $lock packages {}] 1] {
        set fields [lindex $node 1]
        dict set edges $name [dict keys [lindex [dict getdef $fields requires {}] 1]]
    }
    dict for {name children} [dict merge $edges [dict get $solution dependencies]] {
        foreach child $children {dict lappend dependents $child $name}
    }
    set plan {}
    set affected {}
    set requested [dict get $solution requested]
    set selected [dict get $solution selected]
    set checksums [::ttrek::client::recipeChecksums $selected $manifest]
    set roots [dict get $solution roots]
    foreach name [dict get $solution order] {
        set package [dict getdef $manifest $name {}]
        set present [expr {[lindex $package 0] eq "object"}]
        set exact [installed [lindex $package 1] [dict get $selected $name] $prefix]
        set sameFlags [dict getdef $storedFlags $name 0]
        set fields [lindex $package 1]
        set previous [lindex [dict getdef $fields version {}] 1]
        set checksum [dict getdef $checksums $name {}]
        set saved [lindex [dict getdef $fields recipeChecksum {}] 1]
        set reason {}
        if {$checksum ne {} && $saved ne $checksum} {
            if {$saved ne {}} {
                set reason "recipe checksum changed"
            } elseif {$previous eq [dict get $selected $name]} {
                set reason "recipe checksum previously unrecorded"
            }
        }
        set action keep
        if {!$exact || !$sameFlags || $reason ne {} || ($force && [dict exists $requested $name])} {
            set action [expr {[dict exists $roots $name] ? "direct" : "dependency"}]
            dict set affected $name 1
        }
        dict set plan $name [dict create action $action range [dict getdef $roots $name none] \
            present $present exact $exact sameFlags $sameFlags previous $previous reason $reason]
        if {[dict exists $checksums $name]} {dict set plan $name recipeChecksum $checksum}
    }
    set queue [dict keys $affected]
    for {set i 0} {$i < [llength $queue]} {incr i} {
        set child [lindex $queue $i]
        foreach name [dict getdef $dependents $child {}] {
            if {![dict exists $affected $name]} {
                dict set affected $name 1
                if {[dict exists $plan $name]} {dict set plan $name action reverse}
                lappend queue $name
            }
        }
    }
    return $plan
}

proc ::ttrek::pretend {args} {
    lassign [resolver::options {} $args pretend] registry targets strategy force
    reg configure $registry
    set project [projectRoot]
    set venv [file join $project ttrek-venv]
    set spec [resolver::readObject [file join $project ttrek.json] 0 "Invalid project spec or lock JSON"]
    set lock [resolver::readObject [file join $project ttrek-lock.json] 1 "Invalid project spec or lock JSON"]
    reg select
    set manifest [resolver::readObject [file join $venv ttrek-manifest.json] 1 "Invalid installed manifest JSON"]
    set favorOthers [expr {$strategy eq "latest" && [llength $targets] > 0}]
    set solution [resolvePackages $spec $lock $manifest $targets $strategy $favorOthers]
    set plan [resolver::buildPlan $solution [lindex $lock 1] [lindex $manifest 1] [file join $venv local] $force]
    set selected {}
    foreach name [dict get $solution order] {dict set selected $name [dict get $solution selected $name]}
    set labels [expr {$strategy eq "latest" ? {} : [reg languages $selected]}]
    resolver::printPlan $selected $plan $labels
}

proc ::ttrek::resolver::printPlan {selected plan labels} {
    set lines {}
    dict for {name version} $selected {
        set row [dict get $plan $name]
        set action [dict get $row action]
        if {$action eq "keep"} continue
        set line "$name@$version[dict getdef $labels $name {}]"
        if {[dict get $row previous] ne {}} {append line " (from [dict get $row previous])"}
        if {[dict get $row reason] ne {}} {append line " ([dict get $row reason])"}
        if {$action eq "reverse"} {
            append line " (reverse dependency)"
        } elseif {[dict get $row exact] && ![dict get $row sameFlags]} {
            append line " (USE flags changed)"
        }
        lappend lines $line
    }
    if {[llength $lines]} {
        puts "The following packages will be installed:"
        puts [join $lines \n]
    } else {
        puts "Nothing to install!"
    }
}
