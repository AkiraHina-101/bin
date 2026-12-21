# Smart Assembly for HyperMesh 2022.3 (Tcl/Tk 8.5).
# Open a model, then source this file from the HyperMesh Tcl console.
# Preview is read-only. Apply adds memberships in one native Undo step.
namespace eval ::smart_assembly {
    variable window .smart_assembly
    variable plan {}
    variable summary ""
    variable busy 0
}
proc ::smart_assembly::group_names {names} {
    set buckets {};set labels {};set depth {};set assigned {};set groups {}
    set ids [lsort -integer [dict keys $names]]
    foreach id $ids {
        set name [string trim [dict get $names $id] " -_\t"]
        set key {}
        foreach range [regexp -all -inline -indices {[^_-]+} $name] {
            lassign $range start end
            lappend key [string tolower [string range $name $start $end]]
            if {![dict exists $buckets $key]} {
                dict set labels $key [string range $name 0 $end]
                lappend depth [list [llength $key] $key]
            }
            dict lappend buckets $key $id
        }
    }
    # A deeper prefix claims its own members first. A shorter prefix can use only unclaimed members.
    foreach candidate [lsort -integer -decreasing -index 0 $depth] {
        lassign $candidate level key
        set available {}
        foreach id [dict get $buckets $key] {if {![dict exists $assigned $id]} {lappend available $id}}
        if {[llength $available] < 2} {continue}
        foreach id $available {dict set assigned $id 1}
        lappend groups [list [dict get $labels $key] $available Shared]
    }
    foreach id $ids {
        if {[dict exists $assigned $id]} {continue}
        set name [string trim [dict get $names $id] " -_\t"]
        if {$name eq ""} {set name "Component_$id"}
        lappend groups [list $name [list $id] Single]
    }
    return $groups
}
proc ::smart_assembly::component_names {} {
    set names {}
    foreach id [lsort -unique -integer [hm_entitylist comps id all]] {
        dict set names $id [hm_getvalue comps id=$id dataname=name]
    }
    return $names
}
proc ::smart_assembly::members {aid} {
    return [lsort -unique -integer [hm_getvalue assems id=$aid dataname=components]]
}
proc ::smart_assembly::existing_names {} {
    set result {}
    foreach id [lsort -unique -integer [hm_entitylist assems id all]] {
        set name [hm_getvalue assems id=$id dataname=name]
        dict lappend result [string tolower $name] [list $id $name]
    }
    return $result
}
proc ::smart_assembly::plan_for {names existing} {
    set groups [group_names $names];set assigned {};set reserved {};set result {}
    foreach group $groups {dict set reserved [string tolower [lindex $group 0]] 1}
    foreach group $groups {
        lassign $group base ids kind
        set serial 1
        while {1} {
            set name $base
            if {$serial > 1} {set name [format "%s (%d)" $base $serial]}
            set key [string tolower $name]
            if {![dict exists $assigned $key] && ($serial == 1 || ![dict exists $reserved $key])} {
                if {![dict exists $existing $key]} {set aid 0;set before {};break}
                set candidates [dict get $existing $key]
                if {[llength $candidates] > 1} {
                    set exact {}
                    foreach item $candidates {if {[lindex $item 1] eq $name} {lappend exact $item}}
                    set candidates $exact
                }
                if {[llength $candidates] == 1} {lassign [lindex $candidates 0] aid name;set before [members $aid];break}
            }
            incr serial
        }
        dict set assigned $key 1
        set add {}
        foreach id $ids {if {$id ni $before} {lappend add $id}}
        lappend result [dict create name $name ids $ids kind $kind aid $aid before $before add $add]
    }
    return $result
}
proc ::smart_assembly::snapshot {} {
    set names [component_names]
    return [list [hm_info currentfile] $names [plan_for $names [existing_names]]]
}
proc ::smart_assembly::restore_marks {marks1 marks2} {
    foreach index {1 2} marks [list $marks1 $marks2] {
        hm_markclearall $index
        foreach mark $marks {
            set ids [lrange $mark 1 end]
            if {[llength $ids]} {*createmark [lindex $mark 0] $index "by id only" {*}$ids}
        }
    }
}
proc ::smart_assembly::apply {groups} {
    set marks1 [hm_getmarkall 1];set marks2 [hm_getmarkall 2]
    set journal {};set count 0;set made 0;set rollbackErrors {}
    set label "Smart Assembly"
    catch {hm_private_frwk enablehistoryfromtcl 1}
    if {[catch {*startnotehistorystate $label} reason options]} {
        catch {hm_private_frwk enablehistoryfromtcl 0}
        return -options $options $reason
    }
    set failed [catch {
        foreach row $groups {
            set add [dict get $row add]
            if {![llength $add]} {continue}
            set aid [dict get $row aid];set name [dict get $row name]
            set created [expr {!$aid}]
            set phase "write assembly $name"
            if {$created} {
                *createentity assems name=$name
                set aid [hm_latestentityid assems]
                incr made
            }
            lappend journal [list $aid $created $row]
            if {$aid <= 0 || [hm_getvalue assems id=$aid dataname=name] ne $name} {error "Assembly creation/readback failed for $name"}
            *createmark comps 1 "by id only" {*}$add
            if {[lsort -unique -integer [hm_getmark comps 1]] ne $add} {error "Component mark changed for $name"}
            *assemblyaddmark $aid comps 1
            set expected [lsort -integer -unique [concat [dict get $row before] $add]]
            if {[members $aid] ne $expected} {error "Unexpected membership in $name"}
            incr count [llength $add]
        }
    } reason]
    if {$failed} {
        if {$reason eq ""} {set reason "HyperMesh rejected the operation ($phase)"}
        foreach step [lreverse $journal] {
            lassign $step aid created row
            if {[catch {
                set before [dict get $row before];set remove {}
                foreach cid [members $aid] {
                    if {$cid in [dict get $row add] && $cid ni $before} {lappend remove $cid}
                }
                if {[llength $remove]} {
                    *createmark assems 2 "by id only" $aid
                    *createmark comps 1 "by id only" {*}$remove
                    *assemblyremovemark 2 comps 1
                }
                if {[members $aid] ne $before} {error "Assembly membership was not restored"}
                if {$created} {
                    *createmark assems 2 "by id only" $aid
                    if {[hm_getmark assems 2] ne [list $aid]} {error "Could not mark new assembly for rollback"}
                    *deletemark assems 2
                    if {$aid in [hm_entitylist assems id all]} {error "New assembly was not removed"}
                }
            } detail]} {lappend rollbackErrors $detail}
        }
    }
    set ended [catch {*endnotehistorystate $label} historyError]
    catch {hm_private_frwk enablehistoryfromtcl 0}
    set marked [catch {restore_marks $marks1 $marks2} markerError]
    if {[llength $rollbackErrors]} {error "$reason; rollback incomplete: [join $rollbackErrors {; }]. Inspect native Undo."}
    if {$ended} {error "History could not close cleanly: $historyError. Check the model before retrying."}
    if {$failed} {error "No assembly changes kept: $reason"}
    if {$marked} {return [list $count $made "Selection marks could not be restored: $markerError"]}
    return [list $count $made ""]
}
proc ::smart_assembly::preview {} {
    variable window
    variable summary
    variable plan [snapshot]
    lassign $plan model names groups
    set t $window.body.tree
    set rows [$t children {}]
    if {[llength $rows]} {$t delete $rows}
    set pending 0;set singles 0;set index 0
    foreach group $groups {
        set ids [dict get $group ids];set add [dict get $group add]
        set kind [dict get $group kind]
        incr pending [llength $add]
        if {$kind eq "Single"} {incr singles}
        set status [expr {![llength $add] ? "Present" : ([dict get $group aid] ? "Reuse" : "Create")}]
        incr index
        $t insert {} end -id g$index -text [dict get $group name] -values [list [llength $ids] $kind $status]
        foreach id $ids {
            $t insert g$index end -text [dict get $names $id] -values [list $id Component [expr {$id in $add ? "Add" : "Present"}]]
        }
    }
    set summary "[dict size $names] components | [llength $groups] groups | $singles single | $pending to add"
    if {![dict size $names]} {set summary "No Components. Load a model and click Preview."}
    $window.tools.apply configure -state [expr {$pending ? "normal" : "disabled"}]
}
proc ::smart_assembly::commit {} {
    variable window
    variable plan
    variable summary
    if {$plan ne [snapshot]} {preview;error "The model or membership changed. Check the new preview before applying."}
    lassign $plan model names groups
    set pending 0;set creates 0
    foreach row $groups {
        set n [llength [dict get $row add]]
        incr pending $n
        if {$n && ![dict get $row aid]} {incr creates}
    }
    if {!$pending} {return}
    set answer [tk_messageBox -parent $window -title "Smart Assembly" -type yesno -default no -icon question -message "Add $pending Components to their previewed assemblies ($creates new)?\n\nExisting memberships stay. Names, mesh and properties are not changed."]
    if {$answer ne "yes"} {return}
    if {$plan ne [snapshot]} {preview;error "The model changed during confirmation. Review the new preview."}
    lassign [apply $groups] count made note
    preview
    set summary "Added $count memberships | $made created | 0 to add"
    if {$note ne ""} {tk_messageBox -parent $window -title "Smart Assembly" -icon warning -type ok -message $note}
}
proc ::smart_assembly::run {callback} {
    variable window
    variable busy
    if {$busy} {return}
    set busy 1
    set failed [catch {$callback} reason]
    set busy 0
    if {$failed && [winfo exists $window]} {tk_messageBox -parent $window -title "Smart Assembly" -icon error -type ok -message $reason}
}
proc ::smart_assembly::close {} {
    variable window
    variable busy
    if {!$busy && [winfo exists $window]} {destroy $window}
}
proc ::smart_assembly::open {} {
    variable window
    package require Tk 8.5
    if {[winfo exists $window]} {raise $window;return}
    toplevel $window
    wm title $window "Smart Assembly"
    wm geometry $window 680x465
    wm minsize $window 470 265
    wm protocol $window WM_DELETE_WINDOW ::smart_assembly::close
    ttk::frame $window.tools -padding {8 6}
    pack $window.tools -side top -fill x
    ttk::button $window.tools.preview -text Preview -command {::smart_assembly::run ::smart_assembly::preview}
    ttk::button $window.tools.apply -text Apply -state disabled -command {::smart_assembly::run ::smart_assembly::commit}
    ttk::button $window.tools.close -text Close -command ::smart_assembly::close
    grid $window.tools.preview -row 0 -column 0 -padx {0 5} -sticky w
    grid $window.tools.apply -row 0 -column 1 -padx {0 5} -sticky w
    grid $window.tools.close -row 0 -column 2 -sticky e
    grid columnconfigure $window.tools 2 -weight 1
    ttk::label $window.tools.note -textvariable ::smart_assembly::summary
    grid $window.tools.note -row 1 -column 0 -columnspan 3 -sticky w -pady {4 0}
    ttk::frame $window.body -padding {8 0 8 8}
    pack $window.body -fill both -expand 1
    ttk::treeview $window.body.tree -columns {id match state} -yscrollcommand [list $window.body.v set] -xscrollcommand [list $window.body.h set]
    foreach {key text width stretch} {#0 {Assembly / Component} 275 1 id {Count / ID} 80 0 match Match 95 0 state Action 85 0} {
        $window.body.tree heading $key -text $text
        $window.body.tree column $key -width $width -stretch $stretch -minwidth [expr {$key eq "#0" ? 145 : 67}]
    }
    ttk::scrollbar $window.body.v -orient vertical -command [list $window.body.tree yview]
    ttk::scrollbar $window.body.h -orient horizontal -command [list $window.body.tree xview]
    grid $window.body.tree -row 0 -column 0 -sticky nsew
    grid $window.body.v -row 0 -column 1 -sticky ns
    grid $window.body.h -row 1 -column 0 -sticky ew
    grid rowconfigure $window.body 0 -weight 1
    grid columnconfigure $window.body 0 -weight 1
    run ::smart_assembly::preview
}
# Keep the grouping functions sourceable in a plain tclsh for offline tests.
if {[llength [info commands hm_entitylist]]} {after idle ::smart_assembly::open}

