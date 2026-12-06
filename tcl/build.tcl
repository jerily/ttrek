# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek::build {}

# The native CLI accepts unambiguous prefixes of single-dash options.
proc ::ttrek::build::parse {command globals arguments} {
    set allowed {-registry -add-pubreg -strategy}
    if {$command eq "gen-script"} {
        lappend allowed -shell -static
    } else {
        lappend allowed -keep -y -u -g -force
        if {$command eq "install"} {lappend allowed -D -save-dev -fail-verbose}
    }
    set options [dict create command $command registry $globals mode local strategy [expr {$command eq "update" ? "latest" : "favored"}] \
        yes 0 force 0 keep 0 saveDev 0 verbose 0 static 0 shell bash targets {}]
    set modes {}
    for {set i 0} {$i < [llength $arguments]} {incr i} {
        set word [lindex $arguments $i]
        if {![string match -* $word]} {
            dict lappend options targets $word
            continue
        }
        set matches {}
        foreach option $allowed {
            if {[string first $word $option] == 0} {lappend matches $option}
        }
        if {$word eq "-" || ![llength $matches]} {
            if {$command eq "gen-script"} {error "Unknown gen-script option: $word"}
            error "unknown $command option: $word"
        }
        if {[llength $matches] > 1} {error "ambiguous option \"$word\""}
        set option [lindex $matches 0]
        if {$option in {-registry -strategy -shell}} {
            if {[incr i] == [llength $arguments]} {
                if {$option eq "-registry"} {error "-registry requires a directory or API URL"}
                error "\"$word\" option requires an additional argument"
            }
            set value [lindex $arguments $i]
        }
        switch -exact -- $option {
            -registry {dict lappend options registry -registry $value}
            -add-pubreg {dict lappend options registry -add-pubreg}
            -strategy {dict set options strategy $value}
            -shell {dict set options shell $value}
            -u - -g {
                set mode [expr {$option eq "-u" ? "user" : "global"}]
                dict set modes $mode 1
                dict set options mode $mode
            }
            -keep {dict set options keep 1}
            -force {dict set options force 1}
            -static {dict set options static 1}
            -y {dict set options yes 1}
            -D - -save-dev {dict set options saveDev 1}
            -fail-verbose {dict set options verbose 1}
        }
    }
    if {$command eq "update" && [dict size $modes] > 1} {
        puts stderr "error: conflicting options -u and -g"
        error ""
    }
    if {[dict get $options strategy] ni {latest favored locked}} {
        if {$command eq "gen-script"} {error "Invalid strategy: use latest, favored, or locked"}
        error "invalid strategy: expected latest, favored, or locked"
    }
    return $options
}

proc ::ttrek::build::runHook {name} {
    set prepared [::ttrek::scriptCLI::prepare {} $name]
    if {[llength $prepared]} {::ttrek::scriptCLI::executePrepared $prepared {}}
}

proc ::ttrek::build::renderHook {spec name} {
    lassign [dict getdef [lindex $spec 1] scripts {}] type scripts
    if {$type ne "object" || ![dict exists $scripts $name]} {return ""}
    lassign [dict get $scripts $name] type body
    if {$type ne "string"} {error "$name must be a shell script string"}
    return [format {
(
cd "$PROJECT_HOME"
%s
)
} $body]
}

proc ::ttrek::changePackages {command args} {
    set options [build::parse $command {} $args]
    set targets [dict get $options targets]
    set wholeProject [expr {![llength $targets]}]
    reg configure [dict get $options registry]
    if {[catch {nativeProcess run [list /bin/sh -c [resource check_dependencies.sh]]}]} {
        error "external dependency check failed"
    }
    variable installation::keep
    variable installation::built
    state [dict get $options mode] 1 {
        set keep [dict get $options keep]
        set built 0
        reg select
        beforeRead
        snapshot::ensure
        stateOp begin
        if {$command eq "install"} {
            set ::env(IS_TTY) [isTerminal]
            if {[dict get $options verbose]} {set ::env(TTREK_FAIL_VERBOSE) 1}
            if {$wholeProject} {
                set flags [resolver::globalFlags [lindex [stateRead manifest] 1]]
                installation::project check $flags
            }
            build::runHook preInstall
        }
        set confirmed [installOrUpdate $options]
        if {$confirmed} {snapshot::amend}
        stateOp clearDirty
        if {$command eq "install"} {
            if {$wholeProject} {installation::project build $flags}
            build::runHook postInstall
        }
        if {$built && !$keep} {
            foreach dir {shared-source download} {installation::cleanPath [file join [stateOp workdir] build $dir]}
        }
        if {$confirmed} {installation::pruneEmptyDirs}
    }
    afterRead
}

proc ::ttrek::gen-script {args} {
    set options [build::parse gen-script {} $args]
    set shell [dict get $options shell]
    if {$shell ni {sh bash}} {error "Unsupported shell: use bash or sh"}
    reg configure [dict get $options registry]
    state script 0 {
        set spec [stateRead spec]
        set lock [stateRead lock]
        set manifest [stateRead manifest]
        set flags [resolver::globalFlags [lindex $manifest 1]]
        if {[dict get $options static]} {dict set flags static 1}
        set nodes {}
        dict for {name enabled} $flags {
            set flag [expr {$enabled ? "+$name" : "-$name"}]
            lappend nodes [list string $flag]
        }
        set fields [lindex $manifest 1]
        dict set fields useFlags [list array $nodes]
        reg select
        set targets [dict get $options targets]
        set result [resolvePackages $spec $lock [list object $fields] $targets [dict get $options strategy] 0]
        set selected {}
        foreach name [dict get $result order] {dict set selected $name [dict get $result selected $name]}
        render prefetch $selected
        set script [build::renderHook $spec preInstall]
        set checks "_ttrek_missing=0\n"
        set count [dict size $selected]
        set index 0
        dict for {name version} $selected {
            lassign [render package $flags $name $version [incr index] $count] preflight body
            append checks $preflight
            append script $body
        }
        if {![llength $targets]} {
            lassign [render project $flags] preflight body
            append checks $preflight
            append script $body
        }
        append checks {[ "$_ttrek_missing" = 0 ] || exit 1} \n
        append script [build::renderHook $spec postInstall]
        puts -nonewline "[render header $shell]$checks$script"
    }
}
