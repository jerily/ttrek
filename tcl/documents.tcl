# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek::documents {
    variable paths
    variable roots
    variable sequence 0
    variable lock {}
}

proc ::ttrek::documents::readText {path} {
    set input [open $path r]
    try {
        fconfigure $input -encoding utf-8 -translation lf
        return [read $input]
    } finally {close $input}
}

proc ::ttrek::resource {name} {
    return [documents::readText [file join //zipfs:/app/ttrek $name]]
}

proc ::ttrek::documents::write {path node {atomic 0} {ending {}}} {
    variable sequence
    set body [::ttrek::jsonio::serialize $node 1 1]
    if {$atomic} {
        while 1 {
            set temporary $path.tmp.[pid].[incr sequence]
            try {
                set channel [open $temporary {WRONLY CREAT EXCL} 0666]
                break
            } trap {POSIX EEXIST} {} {continue}
        }
    } else {set channel [open $path w]}
    try {
        try {
            fconfigure $channel -encoding utf-8 -translation lf
            puts -nonewline $channel $body$ending
        } finally {close $channel}
        if {$atomic} {
            if {[file exists $path]} {file attributes $temporary -permissions [file attributes $path -permissions]}
            ::ttrek::renameEntry $temporary $path
        }
    } finally {if {$atomic} {file delete -- $temporary}}
}

proc ::ttrek::documents::newSpec {name version} {
    list M [list name [list S $name] version [list S $version] scripts {M {}} dependencies {M {}} devDependencies {M {}}]
}

proc ::ttrek::documents::newLock {save} {
    set fields {}
    if {$save} {set fields [::ttrek::registries::saved]}
    list M [concat $fields {packages {M {}} dependencies {M {}}}]
}

proc ::ttrek::initFiles {directory name version} {
    foreach {doc node} [list spec [documents::newSpec $name $version] lock [documents::newLock 1]] {
        set path [file join $directory [expr {$doc eq "spec" ? "ttrek.json" : "ttrek-lock.json"}]]
        try {documents::write $path $node} on error {message options} {
            puts stderr "error: initializing $doc file failed"
            return -options $options $message
        }
    }
}

proc ::ttrek::documents::loadObject {path optional diagnostic} {
    if {$optional && ![file exists $path]} {return {M {}}}
    if {[catch {::ttrek::jsonio::decode [readText $path] 1} root]} {
        puts stderr "error: could not read $path"
        error $diagnostic
    }
    if {[lindex $root 0] ne "M"} {error $diagnostic}
    return $root
}

proc ::ttrek::documents::acquire {} {
    variable lock
    variable paths
    if {[catch {open [file join $paths(venv) .lock] {WRONLY CREAT}} channel]} {
        puts stderr "error: creating lock file failed"
        error ""
    }
    if {[catch {::ttrek::lockChannel $channel}]} {
        close $channel
        puts stderr "error: acquiring lock failed - some other process is running"
        error ""
    }
    set lock $channel
}

proc ::ttrek::documents::initialize {mode locking} {
    variable paths
    variable roots
    switch -- $mode {
        local - script {
            if {[catch {::ttrek::projectRoot} home]} {
                puts stderr "error: $home"
                puts stderr "error: getting project home directory failed"
                error ""
            }
        }
        user {set home [file join $::env(HOME) .ttrek]}
        global {set home /usr/local/share/ttrek}
        default {error "Unknown installation mode"}
    }
    set paths(home) $home
    set paths(venv) [file join $home ttrek-venv]
    set paths(spec) [file join $home ttrek.json]
    set paths(lock) [file join $home ttrek-lock.json]
    set paths(manifest) [file join $paths(venv) ttrek-manifest.json]
    if {$mode in {user global}} {
        file mkdir $home
        if {![file exists $paths(spec)]} {write $paths(spec) [newSpec system-created-project 1.0.0]}
        if {![file exists $paths(lock)]} {write $paths(lock) [newLock 0]}
    }
    if {$mode ne "script"} {::ttrek::stateOp skeleton}
    if {$locking} {
        try {acquire} on error {msg opts} {puts stderr "error: could not lock file"; return -options $opts $msg}
    }
    foreach doc {spec lock} {set roots($doc) [loadObject $paths($doc) [expr {$doc eq "lock"}] "Invalid project spec or lock JSON"]}
    set roots(manifest) [loadObject $paths(manifest) 1 "Invalid installed manifest JSON"]
}

proc ::ttrek::state {mode locking script {failureMode report}} {
    variable documents::paths
    variable documents::roots
    variable documents::lock
    if {[info exists paths(home)]} {error "An installation is already open"}
    if {$locking && $mode eq "script"} {error "Cannot lock a read-only script view"}
    try {
        try {documents::initialize $mode $locking} on error {message options} {
            if {$failureMode eq "report"} {puts stderr "error: initializing ttrek state failed"}
            if {$failureMode eq "message"} {error "initializing ttrek state failed"}
            return -options $options $message
        }
        uplevel 1 $script
    } finally {
        unset -nocomplain paths roots
        if {$lock ne {}} {close $lock; set lock {}}
    }
}

proc ::ttrek::stateRead {document {format label}} {
    variable documents::roots
    if {$format eq "raw"} {return $roots($document)}
    return [jsonio::convert label $roots($document)]
}

# Raw object members are ordered pairs, including repeated keys from older manifests.
proc ::ttrek::documents::edit {node path op value {fold 0}} {
    if {[lindex $node 0] ne "M"} {error "Expected an object in installation document"}
    set pairs [lindex $node 1]
    set key [lindex $path 0]
    set index [::ttrek::jsonio::memberIndex $node $key $fold]
    if {$index < 0 && $op eq "get"} {error "Missing installation document field"}
    if {$index < 0 && $op eq "delete"} {return $node}
    if {[llength $path] > 1} {
        set child [expr {$index < 0 ? {M {}} : [lindex $pairs $index+1]}]
        set value [edit $child [lrange $path 1 end] $op $value $fold]
        if {$op eq "get"} {return $value}
        set op put
    }
    if {$op eq "get"} {return [lindex $pairs $index+1]}
    if {$op eq "delete"} {
        set pairs [lreplace $pairs $index $index+1]
    } elseif {$index < 0 || $op eq "append"} {
        lappend pairs $key $value
    } else {lset pairs $index+1 $value}
    return [list M $pairs]
}

proc ::ttrek::documents::field {op document path {value {}}} {
    variable roots
    variable lock
    if {$lock eq {}} {error "Installation lock required"}
    if {![llength $path] || ![info exists roots($document)]} {error "Invalid installation document path"}
    set result [edit $roots($document) $path $op $value]
    if {$op eq "get"} {return $result}
    set roots($document) $result
}

proc ::ttrek::documents::fileList {name} {
    variable paths
    variable roots
    set pkg [lindex [::ttrek::jsonio::member $roots(manifest) $name 1] 1]
    set files [lindex [::ttrek::jsonio::member $pkg files 1] 1]
    if {$files eq {}} {return {}}
    if {[lindex $files 0] ne "L"} {error "Invalid installed file list"}
    set prefix [file dirname [file normalize [file join $paths(venv) local .anchor]]]
    set result {}
    foreach item [lindex $files 1] {
        lassign $item type name
        if {$type ne "S" || [file pathtype $name] ne "relative" || [lindex [split $name /] end] in {{} .} || ".." in [split $name /]} {
            error "Invalid installed file path"
        }
        set path [file join $prefix $name]
        set parent [file dirname [file normalize [file join [file dirname $path] .anchor]]]
        if {$parent ne $prefix && [string first $prefix/ $parent/] != 0} {error "Installed file is outside the installation prefix"}
        lappend result $path
    }
    return $result
}

proc ::ttrek::documents::removePackage {name} {
    variable roots
    foreach path [fileList $name] {
        if {[catch {file lstat $path info} reason options]} {
            if {[lrange [dict get $options -errorcode] 0 1] eq {POSIX ENOENT}} continue
            return -options $options $reason
        }
        if {$info(type) eq "directory" || [catch {file delete -- $path}]} {
            puts stderr "error: could not delete file [file tail $path]"
            error "error: could not delete package files from existing installation"
        }
    }
    if {[catch {edit $roots(lock) [list packages $name] get {} 1}] ||
        [catch {edit $roots(lock) dependencies get {} 1}]} {
        puts stderr "error: could not remove $name from lock file"
        error ""
    }
    if {[catch {edit $roots(manifest) [list $name] get {} 1}]} {
        puts stderr "error: could not remove $name from spec file"
        error ""
    }
    foreach {doc field} {lock packages lock dependencies spec dependencies spec devDependencies} {
        set roots($doc) [edit $roots($doc) [list $field $name] delete {} 1]
    }
    set roots(manifest) [edit $roots(manifest) [list $name] delete {} 1]
}

proc ::ttrek::stateOp {op args} {
    variable documents::paths
    variable documents::roots
    variable documents::lock
    switch -- $op {
        projectHome {return $paths(home)}
        workdir {return $paths(venv)}
        skeleton {foreach sub {build local tmp} {file mkdir [file join $paths(venv) $sub]}; return}
        withLock {
            if {$lock ne {}} {return [uplevel 1 [lindex $args 0]]}
            documents::acquire
            try {
                stateOp reloadManifest
                return [uplevel 1 [lindex $args 0]]
            } finally {close $lock; set lock {}}
        }
    }
    if {$lock eq {}} {error "Installation lock required"}
    switch -- $op {
        reloadManifest {set roots(manifest) [documents::loadObject $paths(manifest) 1 "Invalid installed manifest JSON"]}
        begin {close [open [file join $paths(venv) .dirty] a]}
        clearDirty {file delete -- [file join $paths(venv) .dirty]}
        checkRemovalFiles {foreach name [lindex $args 0] {documents::fileList $name}}
        removePackage {documents::removePackage [lindex $args 0]}
        save - saveSpec - saveManifest {
            foreach doc [dict get {save {spec lock manifest} saveSpec spec saveManifest manifest} $op] {
                set ending {}
                if {$doc eq "spec" && $args eq "update"} {
                    regexp {\r?\n\Z} [documents::readText $paths(spec)] ending
                }
                documents::write $paths($doc) $roots($doc) [expr {$doc eq "manifest"}] $ending
            }
        }
        default {error "Unknown installation operation"}
    }
}
