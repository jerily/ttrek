# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek::recipe {
    variable stages {download 1 git 1 unpack 1 patch 1 npm_install 2 cd {} env_variable {} autogen 2 configure 2 cmake_config 2 make 3 cmake_make 3 make_install 4 cmake_install 4}
}

proc ::ttrek::recipe::field {obj key} {lindex [::ttrek::jsonio::member $obj $key 1] 1}
proc ::ttrek::recipe::str {obj key {default {}}} {
    lassign [field $obj $key] type value
    expr {$type eq "S" ? $value : $default}
}
proc ::ttrek::recipe::enabled {flags obj} {
    lassign [::ttrek::jsonio::member $obj if] _ condition
    expr {$condition eq {} || [::ttrek::useflags::enabled $flags [::ttrek::jsonio::convert label $condition]]}
}
proc ::ttrek::recipe::sq {value} {return "'[string map [list ' {'"'"'}] $value]'"}
proc ::ttrek::recipe::dq {value} {
    return \"[string map [list \\ \\\\ \" \\\" ` \\` {$(} {\$(}] $value]\"
}
proc ::ttrek::recipe::command {text {logfile {}}} {
    if {$logfile eq {}} {return "$text || fail"}
    return "$text >$logfile 2>&1 || fail $logfile"
}
proc ::ttrek::recipe::log {name} {dq "\$BUILD_LOG_DIR/$name.log"}
proc ::ttrek::recipe::prefix {word choices kind} {
    if {$word in $choices} {return $word}
    set matches [lmap c $choices {if {[string first $word $c] != 0} continue; set c}]
    if {[llength $matches] == 1} {return [lindex $matches 0]}
    set why [expr {[llength $matches] ? "ambiguous" : "bad"}]
    error "$why $kind \"$word\": must be [join [lrange $choices 0 end-1] {, }], or [lindex $choices end]"
}
proc ::ttrek::recipe::relative {value} {
    set parts [split $value /]
    expr {$value ne {} && "" ni $parts && ".." ni $parts && ![regexp {[:\\]} $value]}
}
proc ::ttrek::recipe::archive {step} {
    if {[field $step filename] eq {}} {return {"$DOWNLOAD_DIR/$ARCHIVE_FILE"}}
    set name [str $step filename]
    if {![relative $name] || $name eq "."} {error "archive filename must be a relative path without '..'"}
    return "\"\$DOWNLOAD_DIR\"/[sq $name]"
}

proc ::ttrek::recipe::download {step standalone name} {
    set url [str $step url]
    if {$url eq {}} {error "download requires a nonempty URL string"}
    set path [archive $step]
    set lines [list [command [format {cmd mkdir -p "$(dirname %s)"} $path]]]
    set text [format {( TTREK_DOWNLOAD_FILE=$(mktemp %s.XXXXXX) || exit; trap 'rm -f "$TTREK_DOWNLOAD_FILE"' 0; } $path]
    set checksum {}
    if {[field $step sha256] ne {}} {set checksum [::ttrek::digestValue [str $step sha256]]}
    set args {}
    if {[field $step filename] ne {}} {lappend args [str $step filename]}
    set mirror [::ttrek::client::useMirror $name]
    if {$standalone && $mirror} {
        set fallback [::ttrek::mirrorUrl $url {$PACKAGE-$VERSION} {*}$args]
        append text [format {{ fetch_archive %s %s || fetch_archive %s %s; }} [sq $url] [sq $checksum] [dq $fallback] [sq $checksum]]
    } elseif {$standalone} {
        append text "fetch_archive [sq $url] [sq $checksum]"
    } else {
        append text "cmd [sq [info nameofexecutable]] download"
        if {$checksum ne {}} {append text " -sha256 $checksum"}
        append text [format { %s "$TTREK_DOWNLOAD_FILE"} [sq $url]]
        if {$mirror} {
            append text { "$PACKAGE-$VERSION"}
            foreach arg $args {append text " [sq $arg]"}
        }
    }
    append text [format { || exit; cmd mv -f "$TTREK_DOWNLOAD_FILE" %s )} $path]
    lappend lines [command $text [log download]]
}

proc ::ttrek::recipe::namedSources {steps} {
    set names {}
    set selectedShared 0
    set named 0
    foreach {cmd step} $steps {
        if {$cmd eq "unpack"} {
            foreach key {as into shared select} {
                if {[field $step $key] ne {}} {set named 1; break}
            }
        }
    }
    if {!$named} {return 0}
    foreach {cmd step} $steps {
        if {$cmd eq "unpack"} {
            foreach key {as into shared select} {set $key [field $step $key]}
            if {$select ne {} && ([lindex $select 0] ne "BOOL" || ($as eq {} && $into eq {}))} {
                error "unpack select must be a boolean and requires as or into"
            }
            foreach node [list $as $into] {
                if {$node ne {} && ([lindex $node 0] ne "S" || ![regexp {^[A-Za-z_][A-Za-z0-9_]{0,63}$} [lindex $node 1]])} {
                    error "source names must have 1-64 letters, digits or underscores, starting with a letter or underscore"
                }
            }
            if {$as ne {} && ($into ne {} || [field $step destination] ne {})} {error "unpack as cannot be combined with into or destination; use a later unpack into the named source"}
            if {$shared ne {} && $as eq {}} {error "shared unpack requires as and cannot specify into"}
            if {$shared ne {} && ([lindex $shared 0] ne "S" || ![regexp {^[A-Za-z0-9][A-Za-z0-9._+-]{0,127}$} [lindex $shared 1]])} {
                error "unpack shared must be a key of 1-128 letters, digits, '.', '_', '+', '-', starting with a letter or digit"
            }
            if {$as ne {}} {
                set name [lindex $as 1]
                if {[dict exists $names $name]} {error "source name already declared: $name"}
                dict set names $name [expr {$shared ne {}}]
            }
            if {$into ne {}} {
                set name [lindex $into 1]
                if {![dict exists $names $name]} {error "source must be declared before unpack into: $name"}
                if {[dict get $names $name]} {error "cannot unpack into shared source: $name"}
            }
            if {$select ne {} && [lindex $select 1]} {set selectedShared [expr {$shared ne {}}]}
        } elseif {$selectedShared && $cmd in {patch git autogen}} {
            error "selected source is shared and read-only; cannot use $cmd"
        } elseif {$cmd eq "env_variable"} {
            set name [str $step name]
            if {$name in {SOURCE_DIR _TTREK_UNPACK_ROOT} || [string match _TTREK_SOURCE_* $name]} {
                error "named sources cannot override source variables; use unpack select"
            }
        }
    }
    return 1
}

proc ::ttrek::recipe::unpack {step standalone} {
    set dest [str $step destination]
    if {[field $step destination] ne {} && ![relative $dest]} {error "unpack destination must be a relative path without '..'"}
    set archive [archive $step]
    set alias [str $step as]
    set into [str $step into]
    set shared [str $step shared]
    set select [lindex [field $step select] 1]
    set name [expr {$alias ne {} ? $alias : $into}]
    set var _TTREK_SOURCE_$name
    set root [format {"${%s}"} $var]
    set exe [expr {$standalone ? "" : [sq [info nameofexecutable]]}]
    set lines {}
    if {$shared ne {}} {
        lappend lines [command [format {%s=$(cmd shared_unpack %s %s %s unpack)} $var $archive [sq $shared] $exe] [log unpack]]
    } else {
        if {$alias ne {}} {
            lappend lines [command [format {%s="$ROOT_BUILD_DIR/named-source/${PACKAGE}-${VERSION}"/%s} $var [sq $alias]]] [command "cmd rm -rf $root"]
        }
        if {$name eq {}} {set root {"${_TTREK_UNPACK_ROOT:-$SOURCE_DIR}"}}
        set path $root
        if {$dest ne {}} {append path /[sq $dest]}
        lappend lines [command "cmd mkdir -p $path"]
        set tool [expr {$standalone ? "unpack" : "$exe unpack"}]
        lappend lines [command "cmd $tool $archive $path" [log unpack]]
    }
    if {$alias ne {}} {lappend lines [command "readonly $var"]}
    if {$select ne {} && $select} {lappend lines [command "SOURCE_DIR=$root"]}
    return $lines
}

proc ::ttrek::recipe::options {cmd step flags} {
    set words {}
    foreach option [lindex [field $step options] 1] {
        if {![enabled $flags $option] || [lindex [field $option name] 0] ne "S"} continue
        set name [str $option name]
        set val [field $option value]
        set valued [expr {[lindex $val 0] eq "S"}]
        set word [dq $name]
        switch -- $cmd {
            configure {
                set p [sq [str $option option_prefix --]]
                set word $p[expr {$valued ? [sq $name] : [dq $name]}]
            }
            autogen {if {$valued} {set word [sq [str $step option_prefix --]][sq $name]}}
            cmake_config {if {$valued} {set word -D[sq $name]}}
        }
        if {$valued} {append word =[dq [lindex $val 1]]}
        lappend words $word
    }
    return $words
}

proc ::ttrek::recipe::buildCommand {cmd step flags} {
    set lines {}
    set prefix {}
    if {[lindex [field $step ld_library_path] 0] eq "S" && $cmd in {autogen configure cmake_config make_install}} {
        set prefix "LD_LIBRARY_PATH=[dq [str $step ld_library_path]] "
    }
    switch -- $cmd {
        autogen {
            lappend lines [command {cmd cd "$SOURCE_DIR"}]
            set cmdline "cmd [dq [str $step path ./autogen.sh]]"
            set logfile autogen
        }
        configure {
            set cmdline "cmd [dq [str $step path {$SOURCE_DIR/configure}]] [sq [str $step option_prefix --]]prefix=\"\$INSTALL_DIR\""
            set logfile configure
        }
        cmake_config {
            set cmdline "cmd cmake [dq [str $step source {$SOURCE_DIR}]]"
            append cmdline { -DCMAKE_INSTALL_PREFIX="$INSTALL_DIR" -DCMAKE_PREFIX_PATH="$INSTALL_DIR/"}
            set logfile configure
        }
        make {set cmdline {cmd make}; set logfile build}
        cmake_make {set cmdline {cmd cmake --build "$BUILD_DIR"}; set logfile build}
        cmake_install {set cmdline {cmd cmake --install "$BUILD_DIR"}; set logfile install}
        make_install {
            set target [field $step target]
            set cmdline "cmd make [expr {[lindex $target 0] eq "S" ? [dq [lindex $target 1]] : "install"}]"
            set logfile install
        }
    }
    if {$cmd in {make cmake_make} && [field $step parallel] ne {}} {
        lassign [field $step parallel] type value
        set threads {}
        if {$type eq "BOOL"} {
            if {$value} {set threads {"$DEFAULT_THREADS"}}
        } elseif {$type eq "N" && $value ne "null"} {
            set threads [sq [expr {int($value)}]]
        } else {error "error while parsing \"$cmd\" cmd: option \"parallel\" must be a boolean or a number"}
        if {$threads ne {}} {append cmdline [expr {$cmd eq "make" ? " -j" : " --parallel "}] $threads}
    }
    if {$cmd in {cmake_make cmake_install}} {
        if {[lindex [field $step config] 0] eq "S"} {append cmdline " --config=[sq [str $step config]]"}
    } else {foreach opt [options $cmd $step $flags] {append cmdline " $opt"}}
    lappend lines [command $prefix$cmdline [log $logfile]]
}

proc ::ttrek::recipe::stepLines {cmd step flags standalone package} {
    switch -- $cmd {
        cd {return [list [command "cmd cd [dq [str $step dirname {$BUILD_DIR}]]"]]}
        download {return [download $step $standalone $package]}
        unpack {return [unpack $step $standalone]}
        env_variable {
            set name [str $step name]
            if {[lindex [field $step name] 0] ne "S"} {error {error while parsing "env_variable" cmd: no name or name is not a string}}
            if {$name eq {}} {error "shell variable name cannot be an empty string"}
            if {![regexp {^[A-Za-z_]} $name]} {error "the first character in the variable name \"$name\" is invalid"}
            if {[regexp -indices {[^A-Za-z0-9_]} $name index]} {
                error "character at index [lindex $index 0] in the variable name \"$name\" is invalid"
            }
            set op [prefix [str $step op append] {set append prepend unset} "operation mode for environment variable"]
            if {$op eq "unset"} {return [list [command "unset $name"]]}
            if {[lindex [field $step value] 0] ne "S"} {error {error while parsing "env_variable" cmd: no value or value is not a string for set/append/prepend operation}}
            set value [dq [str $step value]]
            set old [format {"${%s}"} $name]
            if {$op eq "append"} {set value "$old' '$value"}
            if {$op eq "prepend"} {set value "$value' '$old"}
            return [list [command "$name=$value"] [command "export $name"]]
        }
        patch {
            if {[lindex [field $step filename] 0] ne "S"} {error {error while parsing "patch" cmd: no filename or filename is not a string}}
            set file [sq [str $step filename]]
            set text [format {cat "$PATCH_DIR"/patch-"$PACKAGE"-"$VERSION"-%s | cmd patch} $file]
            if {[lindex [field $step p_num] 0] eq "S"} {append text " -p[sq [str $step p_num]]"}
            return [list [command {cd "$SOURCE_DIR"}] [command $text "\"\$BUILD_LOG_DIR\"/patch-$file.log"]]
        }
        git {
            if {[lindex [field $step url] 0] ne "S"} {error {error while parsing "git" cmd: no url or url is not a string}}
            set text [format {cmd git -C "$SOURCE_DIR" clone %s --depth 1 --single-branch} [sq [str $step url]]]
            if {[lindex [field $step branch] 0] eq "S"} {append text " --branch [sq [str $step branch]]"}
            foreach key {recurse-submodules shallow-submodules} {
                lassign [field $step $key] type value
                if {$type eq "BOOL" && $value} {append text " --$key"}
            }
            return [list [command "$text ." [log download]] [command {find "$SOURCE_DIR" -name '.git' -print0 | xargs -0 rm -rf}]]
        }
        npm_install {
            set packages [field $step packages]
            if {$packages ne {} && [lindex $packages 0] ne "L"} {error "the package property is not an array"}
            set text "npm install"
            foreach pkg [lindex $packages 1] {
                if {[lindex $pkg 0] ne "S"} {error "element in the package property does not have a string type"}
                append text " [sq [lindex $pkg 1]]"
            }
            return [list [command {_NPM_SAVE_PWD="$(pwd)" && cd "$PROJECT_HOME"}] \
                [command {[ -f package.json -a -d node_modules ] || npm init -y} [log npm_init]] \
                [command $text [log npm_install]] [command {cd "$_NPM_SAVE_PWD"}]]
        }
        default {return [buildCommand $cmd $step $flags]}
    }
}

proc ::ttrek::recipe::compile {name version instructions flags local standalone} {
    variable stages
    if {[lindex $instructions 0] ne "L"} {error "build instructions must be an array"}
    set steps {}
    foreach step [lindex $instructions 1] {
        if {![enabled $flags $step]} continue
        set cmd [prefix [str $step cmd] [dict keys $stages] command]
        if {$local && [dict get $stages $cmd] eq "1"} continue
        lappend steps $cmd $step
    }
    set named [expr {!$local && [namedSources $steps]}]
    set lines [list [expr {$named ? {_TTREK_UNPACK_ROOT="$SOURCE_DIR"; readonly _TTREK_UNPACK_ROOT} : {_TTREK_UNPACK_ROOT=''}}]]
    foreach {cmd step} $steps {
        if {$cmd eq "autogen" && [str $step path] eq "autoconf"} {set lines [linsert $lines 0 require_autoconf]}
        set stage [dict get $stages $cmd]
        if {$stage ne {}} {lappend lines "stage $stage"}
        lappend lines {*}[stepLines $cmd $step $flags $standalone $name]
    }
    lappend lines ok
    if {$standalone} {
        set source [expr {$local ? {"$PROJECT_HOME"} : "''"}]
        set head [format [::ttrek::resource script_package.sh] [sq $name] [sq $version] $source]
    } else {
        set home [::ttrek::stateOp projectHome]
        set venv [::ttrek::stateOp workdir]
        set source [expr {$local ? $home : ""}]
        set head [format [::ttrek::resource install_common_dynamic.sh] [sq $name] [sq $version] [sq [file join $venv build]] \
                      [sq [file join $venv local]] [sq $source] [sq $home]]
        append head "\nshared_archive_hash() { [sq [info nameofexecutable]] checksum \"\$1\"; }\n"
        append head [::ttrek::resource install_common_static.sh] "\n" {PKG_CUR="${1:-1}"} "\n" {PKG_TOT="${2:-1}"} "\n"
    }
    return "$head\n[join $lines \n]\n"
}
