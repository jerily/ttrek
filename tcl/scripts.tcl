# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek::scriptCLI {}

# As in Tcl_ParseArgsObjv, recognized switches can appear among positional
# arguments. Unrecognized words are passed to the selected operation.
proc ::ttrek::scriptCLI::options {words switches} {
    set options {}
    set rest {}
    for {set i 0} {$i < [llength $words]} {incr i} {
        set word [lindex $words $i]
        set key {}
        if {[string length $word] >= 2 && [string index $word 0] eq "-"} {
            foreach switch $switches {
                if {[string first $word $switch] == 0} {set key $switch; break}
            }
        }
        switch -- $key {
            -u - -g {dict set options $key 1}
            -package - -script {
                if {[incr i] == [llength $words]} {error "\"$word\" option requires an additional argument"}
                dict set options $key [lindex $words $i]
            }
            default {lappend rest $word}
        }
    }
    return [list $options $rest]
}

proc ::ttrek::scriptCLI::mode {options} {
    if {[dict exists $options -u] && [dict exists $options -g]} {error "conflicting options -u and -g"}
    if {[dict exists $options -u]} {return user}
    if {[dict exists $options -g]} {return global}
    return local
}

proc ::ttrek::scriptCLI::fileReference {node} {
    lassign $node type fields
    if {$type ne "M" || ![dict exists $fields file] ||
        [llength $fields] != 2 * (1 + [dict exists $fields args] + [dict exists $fields package])} {
        error "scripts must have string bodies or a file reference with optional package and args"
    }
    lassign [dict get $fields file] type relative
    if {$type ne "S" || $relative eq "" || [string first \x00 $relative] >= 0 ||
        [file pathtype $relative] ne "relative" || ".." in [file split $relative]} {
        error "script file must be a nonempty relative path without '..'"
    }
    set package {}
    if {[dict exists $fields package]} {
        lassign [dict get $fields package] type package
        if {$type ne "S" || ($package ne "<self>" && ![::ttrek::client::validComponent $package])} {
            error "script package must be a package name or <self>"
        }
    }
    lassign [dict getdef $fields args {L {}}] type items
    if {$type ne "L"} {error "script args must be an array of strings"}
    set defaults {}
    foreach item $items {
        if {[lindex $item 0] ne "S"} {error "script args must be an array of strings"}
        lappend defaults [lindex $item 1]
    }
    return [list $relative $package $defaults]
}

proc ::ttrek::scriptCLI::validate {scripts} {
    if {[lindex $scripts 0] ne "M"} {error "recipe scripts must be an object"}
    foreach {name body} [lindex $scripts 1] {
        if {$name eq ""} {error "recipe script names must not be empty"}
        if {[lindex $body 0] eq "S"} continue
        if {[lindex [fileReference $body] 1] eq ""} {error "cached file references require a package"}
    }
}

proc ::ttrek::scriptCLI::installedEntry {package} {
    set entry [lindex [::ttrek::jsonio::member [::ttrek::stateRead manifest raw] $package] 1]
    if {[lindex $entry 0] ne "M"} {error "package \"$package\" is not installed in this environment"}
    return $entry
}

proc ::ttrek::scriptCLI::definitions {package} {
    if {$package eq ""} {
        set scripts [lindex [::ttrek::jsonio::member [::ttrek::stateRead spec raw] scripts 1] 1]
        if {$scripts ne "" && [lindex $scripts 0] ne "M"} {error "scripts must be an object"}
    } else {
        set entry [installedEntry $package]
        set scripts [lindex [::ttrek::jsonio::member $entry scripts] 1]
        lassign [lindex [::ttrek::jsonio::member $entry version] 1] type version
        if {$scripts eq "" || $type ne "S" || $version eq ""} {
            error "package \"$package\" has no cached recipe scripts; reinstall it with 'ttrek install -force $package' in this environment"
        }
        validate $scripts
    }
    return $scripts
}

proc ::ttrek::scriptCLI::edit {scripts name args} {
    set pairs [lindex $scripts 1]
    set i [::ttrek::jsonio::memberIndex $scripts $name 1]
    if {$i < 0} {set i [llength $pairs]}
    set replacement {}
    if {[llength $args]} {set replacement [list $name [list S [lindex $args 0]]]}
    if {$i < [llength $pairs] || [llength $replacement]} {
        set pairs [lreplace $pairs $i $i+1 {*}$replacement]
        set field [::ttrek::jsonio::member [::ttrek::stateRead spec raw] scripts 1]
        set key [expr {[llength $field] ? [lindex $field 0] : "scripts"}]
        ::ttrek::documents::field put spec [list $key] [list M $pairs]
    }
    ::ttrek::stateOp saveSpec
}

# Resolve file references before entering the installation environment.
# Executing the original file preserves its shebang, $0 and sibling paths.
proc ::ttrek::scriptCLI::readDefinition {package name} {
    set scripts [definitions $package]
    set node [lindex [::ttrek::jsonio::member $scripts $name 1] 1]
    if {$node eq ""} {return {}}
    lassign $node type fields
    if {$type eq "S"} {return [list $fields {} {}]}
    lassign [fileReference $node] relative target defaults
    if {$target eq "<self>"} {set target $package}
    set root [::ttrek::stateOp projectHome]
    if {$target ne ""} {
        set entry [installedEntry $target]
        lassign [lindex [::ttrek::jsonio::member $entry version] 1] type version
        if {![::ttrek::client::validComponent $target] || $type ne "S" || ![::ttrek::client::validComponent $version]} {
            error "invalid installed package name or version for script: $target"
        }
        set root [::ttrek::stateOp workdir]
        set relative [file join local lib $target$version $relative]
    }
    set path $root
    foreach part [lrange [file split $relative] 0 end-1] {
        set path [file join $path $part]
        if {[catch {file type $path} type] || $type ne "directory"} {
            error "script file requires an existing directory at $path"
        }
    }
    set path [file join $root $relative]
    if {[catch {file type $path} type] || $type ne "file"} {
        error "script file must be an existing regular file: $path"
    }
    set chan [open $path r]
    try {
        fconfigure $chan -encoding utf-8
        set body [read $chan]
    } finally {
        close $chan
    }
    if {[string first \x00 $body] >= 0} {error "script file must not contain NUL bytes"}
    return [list $body $path $defaults]
}

proc ::ttrek::scriptCLI::prepare {package name} {
    set definition [readDefinition $package $name]
    if {![llength $definition]} {return {}}
    lassign $definition body path defaults
    if {$path ne ""} {
        if {![file executable $path]} {error "script file is not executable: $path"}
        return [list $path 0 $defaults]
    }
    set tmp [file join [::ttrek::stateOp workdir] tmp]
    file mkdir $tmp
    set chan [file tempfile path [file join $tmp script-XXXXXX.sh]]
    try {
        try {
            fconfigure $chan -encoding utf-8
            puts -nonewline $chan $body
        } finally {
            close $chan
        }
        file attributes $path -permissions 0700
    } on error {message options} {
        file delete -- $path
        return -options $options $message
    }
    return [list $path 1 {}]
}

proc ::ttrek::scriptCLI::executePrepared {prepared tail} {
    lassign $prepared path temporary defaults
    try {
        if {![info exists ::env(SHELL)] || $::env(SHELL) eq ""} {
            error "environment variable SHELL is not defined or empty"
        }
        ::ttrek::process execute [list $::env(SHELL) -c {exec "$@"} ttrek-script $path {*}$defaults {*}$tail]
    } finally {
        if {$temporary} {file delete -- $path}
    }
}

proc ::ttrek::run {args} {
    beforeRead
    try {
        set tail {}
        set split [lsearch -exact $args --]
        if {$split >= 0} {
            set tail [lrange $args [expr {$split + 1}] end]
            set args [lrange $args 0 [expr {$split - 1}]]
        }
        lassign [scriptCLI::options $args {-u -g -script -package}] options words
        set mode [scriptCLI::mode $options]
        set named [dict exists $options -script]
        set package [dict getdef $options -package {}]
        if {[dict exists $options -package] && ($package eq "" || !$named)} {
            error "-package requires a package name and -script NAME"
        }
        if {$named && ([dict get $options -script] eq "" || [llength $words])} {
            error "named script usage: ttrek run ?-u|-g? ?-package PACKAGE? -script NAME ?-- ARGS...?"
        }
        state $mode 0 {
            if {[catch {snapshot::ensure}]} {error "resetting git repository failed"}
            if {$named} {
                set name [dict get $options -script]
                set prepared [scriptCLI::prepare $package $name]
                if {![llength $prepared]} {
                    set location [expr {$package eq "" ? "the project" : "installed package \"$package\""}]
                    error "there is no named script \"$name\" in $location"
                }
                scriptCLI::executePrepared $prepared $tail
            } else {
                process execute [list {*}$words {*}$tail]
            }
        } message
    } on error {message} {
        error "run subcommand failed: $message"
    }
    afterRead
}

proc ::ttrek::activate {args} {
    lassign [scriptCLI::options $args {-u -g}] options words
    set mode [scriptCLI::mode $options]
    if {[llength $words]} {error {usage: ttrek activate [-u|-g]}}
    state $mode 0 {
        snapshot::ensure
        process activate
    } preserve
}

proc ::ttrek::scripts {args} {
    beforeRead
    lassign [scriptCLI::options $args {-u -g -package}] options words
    if {![llength $words]} {
        error {missing subcommand

Usage: ttrek scripts ?-g|-u? ?-package PACKAGE? subcommand ?args?

Available subcommands:
    add       - adds a named script
    del       - deletes a named script
    ls        - lists defined named scripts
    describe  - describe a named script}
    }
    set token [lindex $words 0]
    set matches {}
    foreach op {add del ls describe} {
        if {$token eq "" || [string first $token $op] == 0} {lappend matches $op}
    }
    if {[llength $matches] != 1} {
        set why [expr {[llength $matches] > 1 ? "ambiguous" : "bad"}]
        error "$why subcommand \"$token\": must be add, del, ls, or describe"
    }
    set op [lindex $matches 0]
    set mode [scriptCLI::mode $options]
    set package [dict getdef $options -package {}]
    if {[dict exists $options -package] && ($package eq "" || $op in {add del})} {
        error "-package requires a package name and supports only ls or describe; package scripts are read-only"
    }
    set args [lrange $words 1 end]
    state $mode [expr {$op in {add del}}] {
        set scripts [scriptCLI::definitions $package]
        set signature [dict get {add {script_name script_body} del script_name ls {} describe script_name} $op]
        if {[llength $args] != [llength $signature]} {
            error "wrong # args: should be \"ttrek scripts [string trimright "$op $signature"]\""
        }
        switch -- $op {
            add - del {scriptCLI::edit $scripts {*}$args}
            ls {foreach {name body} [lindex $scripts 1] {puts $name}}
            describe {
                set name [lindex $args 0]
                set body [scriptCLI::readDefinition $package $name]
                if {[llength $body]} {puts [lindex $body 0]} elseif {$package ne ""} {
                    error "there is no named script \"$name\" in the installed package"
                }
            }
        }
    } message
}

# A registry file reference is resolved while its recipe directory is available.
# Cached scripts carry their original shebang and prepend literal default arguments.
proc ::ttrek::scriptCLI::registryScripts {scripts directory} {
    if {[lindex $scripts 0] ne "M"} {error "recipe scripts must be an object"}
    set result {}
    foreach {name node} [lindex $scripts 1] {
        if {$name eq ""} {error "recipe script names must not be empty"}
        lassign $node type fields
        if {$type eq "S"} {lappend result $name $node; continue}
        lassign [fileReference $node] filename package defaults
        if {$package ne ""} {lappend result $name $node; continue}
        set presets {}
        foreach arg $defaults {
            append presets " '" [string map [list ' {'"'"'}] $arg] "'"
        }
        if {![::ttrek::client::validComponent $filename]} {error "Invalid recipe script filename"}
        set path [file join $directory $filename]
        if {[catch {file type $path} kind] || $kind ne "file"} {
            error "Recipe script must be a regular file in its recipe directory: $path"
        }
        set channel [open $path rb]
        try {set body [encoding convertfrom utf-8 [read $channel]]} finally {close $channel}
        if {[string first \x00 $body] >= 0} {error "Recipe script must not contain NUL bytes"}
        if {$presets ne ""} {
            set pos 0
            if {[string range $body 0 1] eq "#!"} {
                set eol [string first \n $body]
                if {$eol < 0} {append body \n; set eol [expr {[string length $body] - 1}]}
                set pos [expr {$eol + 1}]
            }
            set body "[string range $body 0 $pos-1]set --$presets \"\$@\"\n[string range $body $pos end]"
        }
        lappend result $name [list S $body]
    }
    return [list M $result]
}

proc ::ttrek::process {op args} {
    set venv [stateOp workdir]
    if {$op eq "activate"} {set args [list [resource activate.sh] [resource activate.zsh]]}
    nativeProcess $op [stateOp projectHome] $venv [file join $venv local] {*}$args
}
