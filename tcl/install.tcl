# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek::build {namespace path ::ttrek}

# Update only the affected members of the open documents. Other members,
# including duplicates in older projects, retain their original representation.
proc ::ttrek::build::put {document path node} {
    documents::field put $document $path [jsonio::convert unlabel $node]
}

proc ::ttrek::build::recordRequirement {depsVar name version range saveDev} {
    upvar 1 $depsVar deps
    if {$saveDev || [dict exists $deps(devDependencies) $name]} {
        set dest devDependencies
        set other dependencies
    } else {
        set dest dependencies
        set other devDependencies
    }
    if {$range eq ""} {set range ^$version}
    set value [dict getdef $deps($dest) $name [dict getdef $deps($other) $name {}]]
    if {[lindex $value 0] eq "object"} {
        lassign $value type fields
        dict set fields version [list string $range]
        set value [list object $fields]
        if {![dict exists $deps($dest) $name]} {
            documents::field put spec [list $dest $name] [documents::field get spec [list $other $name]]
        }
        documents::field delete spec [list $dest $name version]
        put spec [list $dest $name version] [list string $range]
    } else {
        set value [list string $range]
        put spec [list $dest $name] $value
    }
    dict set deps($dest) $name $value
    if {[dict exists $deps($other) $name]} {
        dict unset deps($other) $name
        documents::field delete spec [list $other $name]
    }
}

proc ::ttrek::build::refreshState {selected plan requested languages saveDev flags} {
    set spec [lindex [stateRead spec] 1]
    set manifest [lindex [stateRead manifest] 1]
    set lock [lindex [stateRead lock] 1]
    if {![dict exists $lock packages]} {put lock packages {object {}}}
    foreach old [dict keys [lindex [dict getdef $lock packages {}] 1]] {
        if {![dict exists $selected $old]} {documents::field delete lock [list packages $old]}
    }
    foreach section {dependencies devDependencies} {
        set deps($section) [lindex [dict getdef $spec $section {}] 1]
    }
    dict for {name version} $selected {
        if {[dict get $plan $name action] eq "keep"} {
            set fields [lindex [dict get $manifest $name] 1]
            if {[dict exists $languages $name]} {
                dict set fields languages [dict get $languages $name]
                documents::field delete manifest [list $name languages]
                put manifest [list $name languages] [dict get $languages $name]
            }
            set locked {}
            foreach key {version recipeChecksum iuse use requires languages} {
                if {[dict exists $fields $key]} {lappend locked $key [documents::field get manifest [list $name $key]]}
            }
            documents::field delete lock [list packages $name]
            documents::field put lock [list packages $name] [list M $locked]
        }
        if {![dict exists $requested $name]} continue
        recordRequirement deps $name $version [dict get $requested $name] $saveDev
    }
    set active [resolver::activeRequirements [dict merge $deps(dependencies) $deps(devDependencies)] $flags]
    set roots {}
    foreach name [lsort [dict keys $active]] {dict set roots $name [list string [dict get $active $name]]}
    documents::field delete lock dependencies
    put lock dependencies [list object $roots]
}

# Record the actual files copied. Older manifests can name files already gone
# from disk, and a rebuild can replace the manifest entry before rollback.
proc ::ttrek::build::backup {workdir name files} {
    stateOp checkRemovalFiles [list $name]
    set dir [file join $workdir tmp $name]
    file delete -force -- $dir
    file mkdir $dir
    set copied {}
    try {
        foreach node [lindex $files 1] {
            set relative [lindex $node 1]
            set source [file join $workdir local $relative]
            try {file lstat $source stat} trap {POSIX ENOENT} {} {continue}
            if {$stat(type) eq "directory"} {error "expected an installed file at $source"}
            set target [file join $dir $relative]
            file mkdir [file dirname $target]
            file copy -- $source $target
            lappend copied $relative
        }
    } on error {message options} {
        file delete -force -- $dir
        return -options $options $message
    }
    return $copied
}

proc ::ttrek::build::retireFiles {workdir name manifest backupsVar} {
    upvar 1 $backupsVar backups
    set files [dict getdef [lindex [dict get $manifest $name] 1] files {array {}}]
    set copied [backup $workdir $name $files]
    dict set backups $name $copied
    foreach relative $copied {file delete -- [file join $workdir local $relative]}
}

proc ::ttrek::build::restoreFiles {workdir name files} {
    foreach relative $files {
        set target [file join $workdir local $relative]
        # A failed build can have removed a parent directory.
        if {[catch {
            file mkdir [file dirname $target]
            if {[file isdirectory $target]} {
                if {[file type $target] ne "link"} {error "expected a file at $target"}
                file delete -- $target
            }
            file rename -force -- [file join $workdir tmp $name $relative] $target
        } message]} {
            puts stderr "error: could not restore package file $relative: $message"
        }
    }
}

# Cache metadata in the lock and manifest only after the installer reports its files.
proc ::ttrek::build::packageMetadata {version recipe flags} {
    set fields [lindex [jsonio::convert label $recipe] 1]
    set dependencies [dict getdef $fields dependencies {object {}}]
    set active [resolver::activeRequirements [lindex $dependencies 1] $flags]
    set requirements {}
    dict for {name range} $active {dict set requirements $name [list S $range]}
    set iuse [dict getdef $fields iuse {array {}}]
    set names [useflags::values $iuse iuse]
    set use [lmap name $names {list S [useflags::signed $name $flags]}]
    set scripts [lindex [jsonio::member $recipe scripts] 1]
    if {$scripts eq ""} {set scripts {M {}}}
    scriptCLI::validate $scripts
    set languages [lindex [jsonio::member $recipe languages] 1]
    if {$languages eq ""} {set languages {L {}}}
    set locked [dict create version [list S $version] requires [list M $requirements] \
        iuse [list L [lmap name $names {list S $name}]] use [list L $use] languages $languages]
    set checksum [recipe::checksum $recipe]
    if {$checksum ne {}} {dict set locked recipeChecksum [list S $checksum]}
    return [list $locked $scripts]
}

proc ::ttrek::installOrUpdate {options} {
    set spec [stateRead spec]
    set lock [stateRead lock]
    set manifest [lindex [stateRead manifest] 1]
    set targets [dict get $options targets]
    set strategy [dict get $options strategy]
    set solution [resolvePackages $spec $lock [list object $manifest] $targets $strategy \
        [expr {$strategy eq "latest" && [llength $targets]}]]
    set workdir [stateOp workdir]
    set plan [resolver::buildPlan $solution [lindex $lock 1] $manifest [file join $workdir local] [dict get $options force]]
    set selected {}
    set builds {}
    set items {}
    foreach name [dict get $solution order] {
        set version [dict get $solution selected $name]
        dict set selected $name $version
        set build [expr {[dict get $plan $name action] ne "keep"}]
        if {$build} {dict set builds $name $version}
        lappend items [list $name $version [expr {$build ? "recipe" : "languages"}]]
    }
    set os $::tcl_platform(os)
    set arch $::tcl_platform(machine)
    client::plan $items $os $arch
    set languages {}
    set labels {}
    dict for {name version} $selected {
        set url [registryInfo root]/$name/$version/languages
        if {[catch {json typed [client::planRead $url]} node] || [lindex $node 0] ne "array"} continue
        set label [installation::languageLabel $node]
        if {$label eq "" && [llength [lindex $node 1]]} continue
        dict set languages $name $node
        if {[dict get $options command] ne "update"} {dict set labels $name $label}
    }
    resolver::printPlan $selected $plan $labels
    flush stdout
    set flags [resolver::globalFlags $manifest]
    set checks "_ttrek_missing=0\n"
    set recipes {}
    set retire {}
    dict for {name version} $builds {
        set recipe [recipe::fetch $name $version $os $arch]
        if {[dict exists $plan $name recipeChecksum] &&
            [dict get $plan $name recipeChecksum] ne [recipe::checksum $recipe]} {
            error "Recipe checksum changed while planning $name@$version; retry the operation"
        }
        set steps [recipe::field $recipe install_script]
        set metapackage [expr {![llength [lindex $steps 1]]}]
        dict set recipes $name $recipe
        dict set metadata $name [build::packageMetadata $version $recipe $flags]
        append checks [recipe::checks $name $version [recipe::field $recipe externalDependencies] $steps $flags]
        if {$metapackage && [dict get $plan $name present] &&
            [llength [lindex [dict getdef [lindex [dict get $manifest $name] 1] files {}] 1]]} {
            lappend retire $name
        }
    }
    recipe::runChecks $checks
    if {![dict get $options yes]} {
        puts -nonewline {Do you want to proceed? [y/N] }
        flush stdout
        if {[gets stdin] ne "y"} {return 0}
    }
    puts ""
    flush stdout
    stateOp skeleton
    set backups {}
    foreach section {dependencies devDependencies} {
        set deps($section) [lindex [dict getdef [lindex $spec 1] $section {}] 1]
    }
    set current 0
    try {
        # Relinquish bundle files before their new owners are installed.
        foreach name $retire {
            build::retireFiles $workdir $name $manifest backups
        }
        dict for {name version} $builds {
            set row [dict get $plan $name]
            set upgrade [expr {[dict get $row present] && ![dict exists $backups $name]}]
            set status [catch {
                if {$upgrade} {
                    build::retireFiles $workdir $name $manifest backups
                }
                set files [installation::installFiles $flags $name $version [dict get $recipes $name] [incr current] [dict size $builds]]
                lassign [dict get $metadata $name] locked scripts
                documents::field put lock [list packages $name] [list M $locked]
                set entry [dict merge $locked [dict create files [list L [lmap file $files {list S $file}]] scripts $scripts]]
                documents::field put manifest [list $name] [list M $entry]
            } message details]
            if {[telemetryEnabled]} {
                catch {telemetry::installed $name $version $os $arch [expr {!$status}] [expr {[dict get $row action] eq "direct"}]}
            }
            if {$status} {return -options $details $message}
            if {[dict exists $solution roots $name]} {
                set range [dict get $solution roots $name]
                if {$range eq ""} {set range ^$version}
                build::recordRequirement deps $name $version $range 0
                puts stderr "Added dependency $name to spec: $range"
            }
        }
    } on error {message details} {
        dict for {name files} $backups {
            if {$name ni $retire} {puts stderr "restoring package files from old installation: $name"}
            build::restoreFiles $workdir $name $files
        }
        return -options $details $message
    }
    build::refreshState $selected $plan [dict get $solution requested] $languages \
        [expr {[dict get $options saveDev] && [llength $targets]}] $flags
    stateOp save [dict get $options command]
    foreach name [dict keys $backups] {file delete -force -- [file join $workdir tmp $name]}
    return 1
}
