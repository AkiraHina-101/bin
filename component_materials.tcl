# Standalone Nastran Component Material CSV tool for HyperMesh 2022.3.
# Source in the HyperMesh Tcl Console. No Material Manager, Python or extra files required.
namespace eval ::comp_mat_csv {
    variable win .comp_mat_csv
    variable fields {E 1 G 2 NU 3 RHO 4 A 5 TREF 6 GE 7 ST 341 SC 343 SS 345}
    variable header {Comp_ID Comp_Name Prop_ID Prop_Name Prop_Card THI Mat_ID Mat_Name Mat_Card Status E G NU RHO A TREF GE ST SC SS}
    variable data {}
    variable saved {}
    variable summary ""
    variable active 0
    variable blocked 0
}
proc ::comp_mat_csv::model_guard {} {
    variable blocked
    if {$blocked} {error "A previous rollback could not be verified. Inspect native Undo before restarting the tool."}
    if {![string equal -nocase [hm_info templatetype] nastran]} {error "Open a Nastran model before using this tool."}
}
proc ::comp_mat_csv::data_value {kind id attr label cards context} {
    if {$attr ni [lindex $context 1] || [hm_attributestatus $kind $id $attr -byid] == 0} {return ""}
    return [hm_getvalue $kind id=$id dataname=$attr]
}
proc ::comp_mat_csv::next_name {base used} {
    set used [string tolower $used]
    set name $base;set index 1
    while {[string tolower $name] in $used} {
        set name [format "%s(%d)" $base $index]
        incr index
    }
    return $name
}
proc ::comp_mat_csv::positive_thickness {value} {
    if {$value eq "" || [catch {decimal $value} canonical]} {return 0}
    return [expr {[lindex $canonical 0] > 0}]
}
proc ::comp_mat_csv::thickness {pid} {
    if {!$pid || [hm_getvalue props id=$pid dataname=cardimage] ne "PSHELL"} {return ""}
    return [data_value props $pid 95 THI PSHELL [list PSHELL [hm_attributelist props $pid id -byid]]]
}
proc ::comp_mat_csv::report {} {
    model_guard
    variable header
    lassign [read_model_entities] cs ps ms
    set records {};set fieldsCache {}
    foreach cid [dict keys $cs] {
        set c [dict get $cs $cid];set pid [dict get $c property];set proph {};set mid 0;set propCard "";set matCard "";set matName "";set thi "";set status UNASSIGN
        if {$pid && [dict exists $ps $pid]} {
            set proph [dict get $ps $pid name]
            set propCard [hm_getvalue props id=$pid dataname=cardimage]
            set mid [dict get $ps $pid material]
            set thi [thickness $pid]
        }
        set materialFields [lrepeat 10 ""]
        if {[catch {
            set elems [hm_getvalue comps id=$cid dataname=elements]
            foreach value [element_values $elems propertyid] {if {$value != $pid} {error "Element Property override"}}
            if {$mid > 0 && [dict exists $ms $mid]} {
                set matName [dict get $ms $mid]
                set matCard [hm_getvalue mats id=$mid dataname=cardimage]
                if {$propCard ni {PSHELL PSOLID}} {error "Property $propCard is not transferable"}
                if {$propCard eq "PSHELL"} {
                    if {[hm_getvalue props id=$pid dataname=MID1_blank] != 0} {error "PSHELL MID1 is disabled"}
                    shell_refs $pid $mid
                }
                if {![dict exists $fieldsCache $mid]} {dict set fieldsCache $mid [material_fields $mid]}
                set materialFields [dict values [dict get $fieldsCache $mid]]
                set status ASSIGNED
            } elseif {$pid && $propCard ni {PSHELL PSOLID}} {
                error "Property $propCard is not a single-material shell or solid"
            }
        } why]} {set status "UNSUPPORTED: $why"}
        dict set records $cid [concat [list $cid [dict get $c name] $pid $proph $propCard $thi $mid $matName $matCard $status] $materialFields]
    }
    return $records
}
proc ::comp_mat_csv::export_to {path} {
    variable header
    set records [report]
    if {![dict size $records]} {error "There are no Components to export"}
    set tmp "$path.[pid].[clock clicks].tmp"
    set stream [::open $tmp {WRONLY CREAT EXCL}]
    set code [catch {
        fconfigure $stream -encoding utf-8 -translation crlf
        puts $stream "\ufeff[join $header ,]"
        dict for {id row} $records {
            set output {}
            foreach value $row {lappend output [csv_field $value]}
            puts $stream [join $output ,]
        }
        ::close $stream
        file rename -force -- $tmp $path
    } msg options]
    if {$code} {catch {::close $stream};catch {file delete -- $tmp};return -options $options $msg}
    return [dict size $records]
}
proc ::comp_mat_csv::parse {text} {
    variable header
    set csv [csv_rows $text]
    if {[string tolower [lindex $csv 0]] ne [string tolower $header]} {error "Choose a CSV exported by Component Materials. Its header must remain unchanged."}
    set result {};set line 1
    foreach row [lrange $csv 1 end] {
        incr line
        lassign $row id from propId propName propCard thi matId name matCard status
        set id [string trim $id];set name [string trim $name];set thi [string trim $thi]
        if {[llength $row] != [llength $header] || ![regexp {^[1-9][0-9]{0,9}$} $id]} {error "Row $line: invalid Component ID or column count"}
        if {[dict exists $result $id]} {dict set result $id issue "Duplicate Component ID";continue}
        set values {};set issue ""
        foreach label [lrange $header 10 end] value [lrange $row 10 end] {dict set values $label [string trim $value]}
        if {$status eq "UNASSIGN"} {
            set issue "UNASSIGN in CSV"
        } elseif {$status ne "ASSIGNED"} {
            set issue "Source not transferable"
        } elseif {$name eq "" || [regexp {[\x00-\x1f\x7f]} $name] || ![string equal -nocase $matCard MAT1]} {
            set issue "Invalid name or material card"
        } elseif {[catch {numeric_key $values}]} {
            set issue "Invalid MAT1 number"
        } elseif {[dict get $values E] eq "" && [dict get $values G] eq "" && [dict get $values NU] eq ""} {
            set issue "MAT1 has no elastic constants"
        } elseif {$thi ne "" && ![positive_thickness $thi]} {
            set issue "THI must be positive or blank"
        }
        dict set result $id [dict create from $from name $name fields $values thi $thi issue $issue]
    }
    if {![dict size $result]} {error "CSV has no Component rows"}
    return $result
}
proc ::comp_mat_csv::target_plan {records} {
    model_guard
    lassign [read_model_entities] comps props materials
    set usage {};set byName {}
    dict for {id comp} $comps {dict incr usage [dict get $comp property]}
    dict for {id name} $materials {if {$id > 0} {dict lappend byName [string tolower $name] $id}}
    set plan {};set mats {};set make {};set rows {};set cache {};set skipped 0;set unassigned 0;set checks 0
    set ids [lsort -unique -integer [concat [dict keys $comps] [dict keys $records]]]
    foreach id $ids {
        set target "";set card "";set imported "";set thi "";set actual "";set pid 0
        if {[dict exists $comps $id]} {
            set target [dict get $comps $id name]
            set pid [dict get $comps $id property]
            if {$pid > 0} {
                set card [hm_getvalue props id=$pid dataname=cardimage]
                set mid [dict get $props $pid material]
                if {$mid > 0 && [dict exists $materials $mid]} {set actual [dict get $materials $mid]}
                set thi [thickness $pid]
            }
        }
        set state "Not in CSV"
        if {[dict exists $records $id]} {
            set entry [dict get $records $id];set imported [dict get $entry name]
            if {[catch {
                if {![dict exists $comps $id]} {error "ID not in model"}
                if {[dict get $entry issue] ne ""} {error [dict get $entry issue]}
                set elems [hm_getvalue comps id=$id dataname=elements]
                set wantCard [csv_card [element_values $elems config]]
                foreach value [element_values $elems propertyid] {if {$value != $pid} {error "Element Property override"}}
                set desired "";set refs {}
                if {$wantCard eq "PSHELL"} {
                    set desired [dict get $entry thi]
                    if {$card eq "PSHELL"} {
                        if {[hm_getvalue props id=$pid dataname=MID1_blank] != 0} {error "PSHELL MID1 is disabled"}
                        set refs [shell_refs $pid [dict get $props $pid material]]
                    }
                }
                set lower [string tolower $imported]
                set sig [numeric_key [dict get $entry fields]]
                set key [list $lower $sig]
                if {![dict exists $cache $key]} {
                    set matches {}
                    if {[dict exists $byName $lower]} {set matches [dict get $byName $lower]}
                    dict for {name matIds} $byName {
                        if {[string first $lower $name] == 0 && [regexp {^\([1-9][0-9]*\)$} [string range $name [string length $lower] end]]} {lappend matches {*}$matIds}
                    }
                    set found 0
                    foreach candidate $matches {
                        if {![catch {numeric_key [material_fields $candidate]} same] && $same eq $sig} {set found $candidate;break}
                    }
                    dict set cache $key $found
                }
                set found [dict get $cache $key]
                set checkT [expr {$wantCard eq "PSHELL" && $desired eq "" && ![positive_thickness $thi]}]
                if {$found && $pid && $card eq $wantCard && [dict get $props $pid material] == $found &&
                    [dict get $usage $pid] == 1 && ($desired eq "" || ($thi ne "" && [decimal $desired] eq [decimal $thi]))} {
                    set state "Assigned"
                    if {$checkT} {append state "; check THI"}
                } else {
                    dict set plan $id [list $pid $wantCard $elems $key $refs $desired]
                    dict set mats $key $found
                    dict set make $key $entry
                    set state "Ready"
                    if {$checkT} {incr checks;append state "; check THI"}
                }
                if {$wantCard eq "PSHELL" && $desired ne ""} {set thi $desired}
                if {$wantCard eq "PSOLID"} {set thi ""}
                set card $wantCard
            } why]} {incr skipped;set state $why}
        }
        if {$actual eq "" && $target ne "" && ![dict exists $plan $id]} {
            incr unassigned
            if {$state ne "UNASSIGN in CSV"} {set state "UNASSIGN: $state"} else {set state UNASSIGN}
        }
        dict set rows $id [list $id $target $imported $actual $card $thi $state]
    }
    return [dict create plan $plan mats $mats make $make rows $rows skipped $skipped unassigned $unassigned checks $checks]
}



proc ::comp_mat_csv::decimal {text} {
    set text [string trim $text]
    if {[string length $text] > 80 || ![regexp {^([+-]?)([0-9]*)(?:\.([0-9]*))?(?:[eE]([+-]?[0-9]+))?$} $text -> sign whole fraction power] || "$whole$fraction" eq ""} {error "Invalid decimal: $text"}
    set power [string trimleft $power +]
    set negative [string match -* $power]
    set power [string trimleft [string trimleft $power -] 0]
    if {$power eq ""} {set power 0}
    if {[string length $power] > 3 || $power > 300} {error "Decimal exponent exceeds supported range"}
    if {$negative} {set power [expr {-$power}]}
    set power [expr {$power - [string length $fraction]}]
    set digits [string trimleft "$whole$fraction" 0]
    if {$digits eq ""} {return {0 0}}
    while {[string index $digits end] eq "0"} {set digits [string range $digits 0 end-1];incr power}
    if {$sign eq "-"} {set digits -$digits}
    return [list $digits $power]
}

proc ::comp_mat_csv::csv_rows {text} {
    # RFC4180 quoted fields, including commas, escaped quotes and newlines.
    set rows {};set row {};set field "";set state plain
    set text [string trimleft $text \ufeff]
    set text [string map [list \r\n \n \r \n] $text]
    foreach char [split $text ""] {
        if {$state eq "quoted"} {
            if {$char eq "\""} {set state closed} else {append field $char}
        } elseif {$state eq "closed" && $char eq "\""} {
            append field $char;set state quoted
        } elseif {$char eq "," || $char eq "\n"} {
            lappend row $field;set field "";set state plain
            if {$char eq "\n"} {if {$row ne {{}}} {lappend rows $row};set row {}}
        } elseif {$state eq "closed"} {error "Unexpected text after CSV quote"} elseif {$char eq "\""} {
            if {$field ne ""} {error "Unexpected CSV quote"};set state quoted
        } else {append field $char}
    }
    if {$state eq "quoted"} {error "Unclosed CSV quote"}
    if {$field ne "" || [llength $row]} {lappend row $field;lappend rows $row}
    return $rows
}

proc ::comp_mat_csv::decode_text {bytes} {
    if {[string range $bytes 0 2] eq "\xef\xbb\xbf"} {return [encoding convertfrom utf-8 [string range $bytes 3 end]]}
    set text [encoding convertfrom utf-8 $bytes]
    if {[encoding convertto utf-8 $text] eq $bytes} {return $text}
    return [encoding convertfrom cp932 $bytes]
}

proc ::comp_mat_csv::csv_field {text} {
    if {[regexp {[,"\n\r]} $text]} {return "\"[string map [list \" \"\"] $text]\""}
    return $text
}

proc ::comp_mat_csv::material_snapshot {} {
    set result [dict create]
    foreach id [lsort -integer [hm_entitylist mats id all]] {
        set attrs [dict create]
        foreach attr [hm_attributelist mats $id id -byid] {dict set attrs $attr [list [hm_attributestatus mats $id $attr -byid] [hm_getvalue mats id=$id dataname=$attr]]}
        dict set result $id [list [hm_getvalue mats id=$id dataname=cardimage] $attrs]
    }
    return $result
}

proc ::comp_mat_csv::element_values {ids field} {
    if {![llength $ids]} {return {}}
    set values [hm_getvalue elems "user_ids=$ids" dataname=$field]
    if {[llength $values] != [llength $ids]} {error "Incomplete element readback for $field"}
    return $values
}

proc ::comp_mat_csv::write_value {change reverse} {
    foreach {kind id field old target} $change break
    set value [expr {$reverse ? $old : $target}]
    *setvalue $kind id=$id $field=$value
    if {[hm_getvalue $kind id=$id dataname=$field] != $value} {error "Native readback failed: $kind $id $field"}
}

proc ::comp_mat_csv::property_content {id} {
    set values [dict create]
    foreach attribute [lsort -integer [hm_attributelist props $id id -byid]] {
        dict set values $attribute [hm_getvalue props id=$id dataname=$attribute]
    }
    return [list [hm_getvalue props id=$id dataname=cardimage] [hm_getvalue props id=$id dataname=materialid] $values]
}

proc ::comp_mat_csv::read_model_entities {} {
    if {![llength [info commands hm_getvalue]] || ![llength [info commands hm_entitylist]]} {
        error "Open this tool inside HyperMesh (hm_getvalue and hm_entitylist are not available here)"
    }
    # In id order: HyperMesh lists entities in its own order (an id given again after a delete comes first), and the reads are compared.
    set newMaterials [dict create 0 {Unassigned}]
    foreach mid [lsort -integer [hm_entitylist mats id all]] {
        dict set newMaterials $mid [hm_getvalue mats id=$mid dataname=name]
    }
    set newProperties [dict create 0 [dict create name {Unassigned} material 0]]
    foreach pid [lsort -integer [hm_entitylist props id all]] {
        set name [hm_getvalue props id=$pid dataname=name]
        set mid [hm_getvalue props id=$pid dataname=materialid]
        if {$mid eq ""} {set mid 0}
        if {![string is integer -strict $mid]} {error "Invalid material reference on property $pid"}
        if {![dict exists $newMaterials $mid]} {dict set newMaterials $mid "Unresolved material"}
        dict set newProperties $pid [dict create name $name material $mid]
    }
    set newComponents {}
    foreach cid [lsort -integer [hm_entitylist comps id all]] {
        set name [hm_getvalue comps id=$cid dataname=name]
        set pid [hm_getvalue comps id=$cid dataname=propertyid]
        if {$pid eq ""} {set pid 0}
        if {![string is integer -strict $pid]} {error "Invalid property reference on component $cid"}
        if {![dict exists $newProperties $pid]} {
            dict set newProperties $pid [dict create name {Unresolved property} material 0]
        }
        dict set newComponents $cid [dict create name $name property $pid]
    }
    return [list $newComponents $newProperties $newMaterials]
}

proc ::comp_mat_csv::history_begin {label} {
    variable historyDepth
    if {![info exists historyDepth]} {set historyDepth 0}
    if {$historyDepth > 0} {incr historyDepth;return}
    catch {hm_private_frwk enablehistoryfromtcl 1}
    if {[catch {*startnotehistorystate $label} message options]} {
        catch {hm_private_frwk enablehistoryfromtcl 0}
        return -options $options $message
    }
    set historyDepth 1
}

proc ::comp_mat_csv::history_end {label} {
    variable historyDepth
    if {[info exists historyDepth] && $historyDepth > 1} {incr historyDepth -1;return}
    set historyDepth 0
    set code [catch {*endnotehistorystate $label} message options]
    catch {hm_private_frwk enablehistoryfromtcl 0}
    if {$code} {return -options $options $message}
}

proc ::comp_mat_csv::csv_card {configs} {
    if {![llength $configs]} {error "No mesh: choose a Property card first"}
    set card ""
    foreach config [lsort -unique -integer $configs] {
        if {$config in {103 104 106 108}} {set next PSHELL} elseif {$config in {204 205 206 208 210 213 215 220}} {set next PSOLID} else {error "Unsupported element type $config"}
        if {$card ne "" && $next ne $card} {error "Mixed shell and solid elements"}
        set card $next
    }
    return $card
}

proc ::comp_mat_csv::numeric_key {values} {
    variable fields
    set key {}
    foreach {label attr} $fields {
        set value [dict get $values $label]
        lappend key [expr {$value eq "" ? {} : [::comp_mat_csv::decimal $value]}]
    }
    return $key
}

proc ::comp_mat_csv::material_fields {mid} {
    variable fields
    if {[hm_getvalue mats id=$mid dataname=cardimage] ne "MAT1"} {error "Only Nastran MAT1 is supported"}
    set attrs [hm_attributelist mats $mid id -byid]
    foreach {label attr} {MCSID 347 MATS1 4417 MATT1 5237 MATEP 5020 MATTEP 5166} {
        if {$attr in $attrs && [hm_getvalue mats id=$mid dataname=$attr] ni {{} 0}} {error "MAT1 uses $label; referenced data is not transferable by CSV"}
    }
    set row {}
    foreach {label attr} $fields {
        dict set row $label [::comp_mat_csv::data_value materials $mid $attr $label MAT1 [list MAT1 $attrs]]
    }
    numeric_key $row
    if {[dict get $row E] eq "" && [dict get $row G] eq "" && [dict get $row NU] eq ""} {error "MAT1 has no elastic constants"}
    return $row
}

proc ::comp_mat_csv::write_material {mid values} {
    variable fields
    foreach {label attr} $fields {
        set value [dict get $values $label]
        if {$value ne ""} {*setvalue mats id=$mid STATUS=2 $attr=$value}
    }
    if {[numeric_key [material_fields $mid]] ne [numeric_key $values]} {error "MAT1 $mid parameters differ from the CSV"}
}

proc ::comp_mat_csv::shell_refs {pid mid} {
    set refs {}
    foreach field {MID2 MID3 MID4} {
        set opts [format "%s_opts" $field]
        if {$field ne "MID4" && [hm_getvalue props id=$pid dataname=$opts] != 1} {continue}
        set value [hm_getvalue props id=$pid dataname=$field]
        if {$value in {{} 0 -1}} {continue}
        if {$value != $mid} {error "PSHELL has a different $field material"}
        lappend refs $field
    }
    return $refs
}

proc ::comp_mat_csv::apply_native {plan mats transfer} {
    set before [::comp_mat_csv::read_model_entities];set physical [::comp_mat_csv::material_snapshot]
    lassign $before c0 p0 m0
    set savedProps {};set used {}
    dict for {id data} $p0 {lappend used [dict get $data name]}
    dict for {cid row} $plan {
        set old [lindex $row 0]
        if {$old && ![dict exists $savedProps $old]} {dict set savedProps $old [::comp_mat_csv::property_content $old]}
    }
    set marks [hm_getmarkall 1];set madeM {};set madeP {};set writes {};set assigned {}
    ::comp_mat_csv::history_begin "Assign CSV Materials to Components"
    set phase "resolve Materials"
    set code [catch {
        dict for {name mid} $mats {
            if {!$mid} {
                set data [dict get $transfer $name]
                set phase "create Material [dict get $data name] from CSV"
                set target [next_name [dict get $data name] [dict values [lindex [::comp_mat_csv::read_model_entities] 2]]]
                *createentity mats cardimage=MAT1 name=$target
                set mid [hm_latestentityid mats]
                if {$mid <= 0 || [dict exists $m0 $mid] || $mid in $madeM} {error "No new Material for $target"}
                lappend madeM $mid
                if {[hm_getvalue mats id=$mid dataname=name] ne $target} {error "Material name readback differs"}
                write_material $mid [dict get $data fields]
                dict set mats $name $mid
                }
        }
        dict for {cid row} $plan {
            lassign $row old card elems material shellRefs thi
            set propName [::comp_mat_csv::next_name [format "CSV_%s_%s" $card $cid] $used]
            set phase "create Property for Component $cid"
            set clone [expr {$old && [hm_getvalue props id=$old dataname=cardimage] eq $card}]
            if {$clone} {*createentitysameas props $old} else {*createentity props cardimage=$card name=$propName}
            set pid [hm_latestentityid props]
            if {$pid <= 0 || [dict exists $p0 $pid] || $pid in $madeP} {error "No new Property for Component $cid"}
            lappend madeP $pid
            if {$clone && [::comp_mat_csv::property_content $pid] ne [dict get $savedProps $old]} {error "Property copy differs for Component $cid"}
            set phase "name Property $pid for Component $cid"
            if {[hm_getvalue props id=$pid dataname=name] ne $propName} {*setvalue props id=$pid name=$propName}
            if {[hm_getvalue props id=$pid dataname=name] ne $propName || [hm_getvalue props id=$pid dataname=cardimage] ne $card} {error "New Property readback differs for Component $cid"}
            lappend used $propName
            set mid [dict get $mats $material]
            set phase "assign Material $mid to Property $pid"
            ::comp_mat_csv::write_value [list props $pid materialid 0 $mid] 0
            foreach field $shellRefs {::comp_mat_csv::write_value [list props $pid $field 0 $mid] 0}
            if {$card eq "PSHELL" && $thi ne ""} {
                *setvalue props id=$pid STATUS=2 95=$thi
                if {[decimal [thickness $pid]] ne [decimal $thi]} {error "Shell thickness was not accepted on Property $pid"}
            }
            set change [list comps $cid propertyid $old $pid]
            set phase "assign Property $pid to Component $cid"
            lappend writes $change
            ::comp_mat_csv::write_value $change 0
            foreach actual [::comp_mat_csv::element_values $elems propertyid] {if {$actual != $pid} {error "Element Property differs on Component $cid"}}
            dict set assigned $cid [list $pid $mid]
        }
        set phase "verify model readback"
        set after [::comp_mat_csv::read_model_entities]
        lassign $after c1 p1 m1
        dict for {cid item} $assigned {dict set c1 $cid property [dict get $c0 $cid property]}
        foreach id $madeP {dict unset p1 $id}
        foreach id $madeM {dict unset m1 $id}
        if {[list $c1 $p1 $m1] ne $before} {error "Unrelated model assignments changed"}
        dict for {id content} $savedProps {if {[::comp_mat_csv::property_content $id] ne $content} {error "Original Property $id changed"}}
        set check [::comp_mat_csv::material_snapshot]
        foreach id $madeM {dict unset check $id}
        if {$check ne $physical} {error "Original Material parameters changed"}
    } problem]
    set errors {}
    if {$code} {
        foreach change [lreverse $writes] {if {[catch {::comp_mat_csv::write_value $change 1} why]} {lappend errors $why}}
        if {![llength $errors]} {
            foreach {kind ids} [list props $madeP mats $madeM] {
                if {![llength $ids]} {continue}
                if {[catch {
                    *createmark $kind 1 "by id only" {*}$ids
                    if {[lsort -integer [hm_getmark $kind 1]] ne [lsort -integer $ids]} {error "Rollback mark differs"}
                    *deletemark $kind 1
                } why]} {lappend errors $why;break}
            }
        }
        if {[catch {
            if {[::comp_mat_csv::read_model_entities] ne $before || [::comp_mat_csv::material_snapshot] ne $physical} {error "Rollback model readback differs"}
            dict for {cid row} $plan {
                lassign $row old card elems
                foreach v [::comp_mat_csv::element_values $elems propertyid] {if {$v != $old} {error "Rollback element readback differs"}}
            }
        } why]} {lappend errors $why}
    }
    if {[catch {::comp_mat_csv::history_end "Assign CSV Materials to Components"} why]} {lappend errors $why}
    if {[catch {
        hm_markclearall 1
        foreach mark $marks {
            set ids [lrange $mark 1 end]
            if {[llength $ids]} {*createmark [lindex $mark 0] 1 "by id only" {*}$ids}
        }
    } why]} {lappend errors $why}
    if {[llength $errors]} {
        set ::comp_mat_csv::blocked 1
        error "$problem. Check native Undo: [join $errors {; }]"
    }
    if {$code} {error "Assignment failed; model restored. Failed to $phase: $problem"}
    return [list $assigned $madeM]
}


proc ::comp_mat_csv::draw {} {
    variable win
    variable data
    variable saved
    variable summary
    set tree $win.body.tree
    set rows [$tree children {}]
    if {[llength $rows]} {$tree delete $rows}
    set saved [list [hm_info currentfile] [target_plan $data]]
    set p [lindex $saved 1]
    set count [dict size [dict get $p plan]]
    dict for {id row} [dict get $p rows] {
        set tag ""
        if {[string match "UNASSIGN*" [lindex $row end]]} {set tag unassigned}
        $tree insert {} end -id $id -values $row -tags $tag
    }
    set summary "$count ready  |  [dict get $p unassigned] UNASSIGN  |  [dict get $p skipped] CSV rows skipped"
    if {![dict size $data]} {append summary "  |  Export A or import CSV in B"}
    $win.tools.apply configure -state [expr {$count ? "normal" : "disabled"}]
}
proc ::comp_mat_csv::load_file {path} {
    variable data
    if {[file size $path] > 16777216} {error "CSV exceeds 16 MB"}
    set f [::open $path rb];set bytes [read $f];::close $f
    set candidate [parse [decode_text $bytes]]
    target_plan $candidate
    set data $candidate
    draw
}
proc ::comp_mat_csv::export_dialog {} {
    variable win
    variable summary
    set file [tk_getSaveFile -parent $win -title "Export Component Materials" -initialfile component_materials.csv -defaultextension .csv -filetypes {{{CSV files} {.csv}}}]
    if {$file ne ""} {set summary "Exported [export_to $file] Component rows, including UNASSIGN"}
}
proc ::comp_mat_csv::import_dialog {} {
    variable win
    set file [tk_getOpenFile -parent $win -title "Import Component Materials" -filetypes {{{CSV files} {.csv}}}]
    if {$file ne ""} {load_file $file}
}
proc ::comp_mat_csv::commit {} {
    variable win
    variable data
    variable saved
    variable summary
    model_guard
    set now [list [hm_info currentfile] [target_plan $data]]
    if {$now ne $saved} {draw;error "The model changed. Review the updated preview before applying."}
    set p [lindex $now 1];set n [dict size [dict get $p plan]]
    if {!$n} {return}
    set msg "Apply $n rows by Component ID? Each Component gets its own Property.\n\nCSV THI replaces existing shell thickness when supplied. Blank THI keeps existing shell thickness. Confirm A and B use the same units."
    if {[dict get $p checks]} {append msg "\n[dict get $p checks] new or existing PSHELLs need thickness checked before solving."}
    if {[tk_messageBox -parent $win -title "Component Materials" -type yesno -default no -icon question -message $msg] ne "yes"} {return}
    model_guard
    if {$now ne [list [hm_info currentfile] [target_plan $data]]} {draw;error "The model changed during confirmation. Review the updated preview."}
    lassign [apply_native [dict get $p plan] [dict get $p mats] [dict get $p make]] assignments made
    draw
    set summary "Assigned [dict size $assignments]  |  [llength $made] new MAT1  |  [dict get [lindex $saved 1] unassigned] UNASSIGN"
    if {[dict get $p checks]} {append summary "  |  Check PSHELL THI"}
}
proc ::comp_mat_csv::run {action} {
    variable win
    variable active
    if {$active} {return}
    set active 1
    set failed [catch {$action} why]
    set active 0
    if {$failed && [winfo exists $win]} {tk_messageBox -parent $win -title "Component Materials" -type ok -icon error -message $why}
}
proc ::comp_mat_csv::close {} {
    variable win
    variable active
    if {!$active && [winfo exists $win]} {destroy $win}
}
proc ::comp_mat_csv::open {} {
    variable win
    package require Tk 8.5
    if {[winfo exists $win]} {raise $win;return}
    toplevel $win
    wm title $win "Component Materials"
    wm geometry $win 845x465
    wm minsize $win 495 290
    wm protocol $win WM_DELETE_WINDOW ::comp_mat_csv::close
    ttk::frame $win.tools -padding {8 6}
    pack $win.tools -side top -fill x
    foreach {name text action col} {export Export... export_dialog 0 import Import... import_dialog 1 refresh Refresh draw 2 apply Apply commit 3} {
        ttk::button $win.tools.$name -text $text -command [list ::comp_mat_csv::run [list ::comp_mat_csv::$action]]
        grid $win.tools.$name -row 0 -column $col -sticky w -padx {0 4}
    }
    $win.tools.apply configure -state disabled
    ttk::button $win.tools.close -text Close -command ::comp_mat_csv::close
    grid $win.tools.close -row 0 -column 4 -sticky e
    grid columnconfigure $win.tools 4 -weight 1
    ttk::label $win.tools.note -textvariable ::comp_mat_csv::summary
    grid $win.tools.note -row 1 -column 0 -columnspan 5 -sticky w -pady {4 0}
    ttk::frame $win.body -padding {8 0 8 8}
    pack $win.body -fill both -expand 1
    ttk::treeview $win.body.tree -show headings -columns {ID Component CSV Current Card THI Status}
    foreach {key text width} {ID ID 54 Component Component 135 CSV {CSV Mat} 135 Current {Model Mat} 135 Card Card 70 THI THI 65 Status Status 210} {
        $win.body.tree heading $key -text $text
        $win.body.tree column $key -width $width -minwidth [expr {$key in {ID Card THI} ? 50 : 72}]
    }
    $win.body.tree tag configure unassigned -foreground "#a14d00"
    ttk::scrollbar $win.body.v -orient vertical -command [list $win.body.tree yview]
    ttk::scrollbar $win.body.h -orient horizontal -command [list $win.body.tree xview]
    $win.body.tree configure -yscrollcommand [list $win.body.v set] -xscrollcommand [list $win.body.h set]
    grid $win.body.tree -row 0 -column 0 -sticky nsew
    grid $win.body.v -row 0 -column 1 -sticky ns
    grid $win.body.h -row 1 -column 0 -sticky ew
    grid rowconfigure $win.body 0 -weight 1
    grid columnconfigure $win.body 0 -weight 1
    run ::comp_mat_csv::draw
}
if {[llength [info commands hm_entitylist]]} {after idle ::comp_mat_csv::open}

