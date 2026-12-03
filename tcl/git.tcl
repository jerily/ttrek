# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek::snapshot {
    variable ignores {/.ttrek-git/ /.lock /build}
}

# Match the error details printed by the original snapshot commands.
proc ::ttrek::snapshot::git {args} {
    try {
        return [{*}$args]
    } on error {message options} {
        lassign [dict get $options -errorcode] domain op code class
        if {$domain eq "TGIT2" && $code ne "" && $class ne ""} {
            puts stderr "Error $code/$class: $message"
            error ""
        }
        return -options $options $message
    }
}

proc ::ttrek::snapshot::initialize {root} {
    # The binding exclusively creates the metadata directory and removes only
    # that new directory if creation of the initial commit fails.
    set oid [git ::tgit2::repository init [file join $root .ttrek-git] $root \
                 {Author Name} author@example.com {Initial commit}]
    puts "initialized empty git repository in $root"
    if {[info exists ::env(TTREK_DEBUG)]} {
        puts "Created initial commit with OID: $oid"
    } else {
        puts "Initialized package environment."
    }
}

proc ::ttrek::snapshot::state {root} {
    set current [file join $root .ttrek-git]
    set legacy [file join $root .git]
    foreach path [list $current $legacy] {
        if {[file exists $path] && ![file isdirectory $path]} {error ""}
    }
    if {[file isdirectory $legacy]} {
        if {[file isdirectory $current]} {
            error "both .git and .ttrek-git exist in ttrek-venv; resolve the conflict before installing"
        }
        return migrate
    }
    if {![file isdirectory $current]} {return initialize}
    if {[catch {::tgit2::repository open $current $root}]} {
        puts stderr "error: opening repository failed"
        error ""
    }
    return [expr {[file exists [file join $root .dirty]] ? "dirty" : "ready"}]
}

# libgit2's status entries are relative to the worktree. Keep a symlink in
# the final component as the unlink target, and stay below real directories.
proc ::ttrek::snapshot::clean {root gitdir} {
    variable ignores
    foreach item [::tgit2::snapshot untracked $gitdir $root $ignores] {
        set directory [string match */ $item]
        set parts [split [string trimright $item /] /]
        if {![llength $parts] || "" in $parts || "." in $parts || ".." in $parts ||
            [lindex $parts 0] in {.ttrek-git .lock build}} {
            error "Invalid untracked path in internal Git repository"
        }
        set path $root
        foreach part [lrange $parts 0 end-1] {
            append path / $part
            if {[file type $path] ne "directory"} {error "Invalid untracked path in internal Git repository"}
        }
        append path / [lindex $parts end]
        if {[info exists ::env(TTREK_DEBUG)]} {
            puts stderr "deleting [expr {$directory ? {directory} : {file}}]: $path"
        }
        if {$directory} {file delete -force -- $path} else {file delete -- $path}
    }
}

proc ::ttrek::snapshot::reset {root gitdir} {
    variable ignores
    git ::tgit2::snapshot reset $gitdir $root $ignores
    if {[info exists ::env(TTREK_DEBUG)]} {puts "Hard reset to HEAD successful."}
    if {[catch {clean $root $gitdir}]} {
        puts stderr "error: cleaning untracked files failed"
        error ""
    }
    if {![info exists ::env(TTREK_DEBUG)]} {puts "Restored package environment to its last working state."}
}

proc ::ttrek::snapshot::ensureLocked {root} {
    set gitdir [file join $root .ttrek-git]
    switch -- [state $root] {
        ready {return}
        initialize {
            try {initialize $root} on error {message options} {
                puts stderr "error: initializing git repository failed"
                return -options $options $message
            }
            return
        }
        migrate {
            set legacy [file join $root .git]
            ::ttrek::renameEntry $legacy $gitdir
            if {[catch {::tgit2::repository configure $gitdir $root}]} {
                ::ttrek::renameEntry $gitdir $legacy
                error "could not migrate the internal Git repository"
            }
            if {![file exists [file join $root .dirty]]} {return}
        }
    }
    # Git restores package records and files. A use-flags edit made after a
    # failed build takes precedence, including the absence of the setting.
    set manifest [lindex [::ttrek::stateRead manifest] 1]
    set flags [::ttrek::installation::savedFlags $manifest]
    try {reset $root $gitdir} on error {message options} {
        puts stderr "error: resetting git repository failed"
        return -options $options $message
    }
    ::ttrek::stateOp reloadManifest
    if {[dict exists $manifest useFlags]} {::ttrek::stateSetFlags $flags} else {::ttrek::stateSetFlags}
}

proc ::ttrek::snapshot::ensure {} {
    set root [::ttrek::stateOp workdir]
    if {[state $root] ne "ready"} {
        ::ttrek::stateOp withLock [list ::ttrek::snapshot::ensureLocked $root]
    }
}

proc ::ttrek::snapshot::amend {} {
    variable ignores
    set root [::ttrek::stateOp workdir]
    set gitdir [file join $root .ttrek-git]
    set oid [git ::tgit2::snapshot amend $gitdir $root $ignores]
    if {[info exists ::env(TTREK_DEBUG)]} {
        puts "Amended commit with OID: $oid"
    } else {
        puts "Saved package environment."
    }
}
