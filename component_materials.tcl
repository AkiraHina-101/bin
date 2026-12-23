# Standalone Nastran Component Material CSV tool for HyperMesh 2022.3.
# Source in the HyperMesh Tcl Console. No Material Manager, Python or extra files required.
if {[llength [info commands winfo]] && [winfo exists .comp_mat_csv]} {
    raise .comp_mat_csv
    return
}
namespace eval ::comp_mat_csv {
    variable win .comp_mat_csv
    variable fields {E 1 G 2 NU 3 RHO 4 A 5 TREF 6 GE 7 ST 341 SC 343 SS 345}
    variable header {Comp_ID Comp_Name Prop_ID Prop_Name Prop_Card THI Mat_ID Mat_Name Mat_Card Status E G NU RHO A TREF GE ST SC SS Current_Comp_ID}
    variable data {}
    variable saved {}
    variable summary ""
    variable active 0
    variable blocked 0
    variable applyNames 0
    variable transfer
    array set transfer {propName 1 matName 1 matValues 1 thickness 1}
    variable optionLabels {propName {Property Name} matName {Material Name} matValues {Material Parameter} thickness Thickness}
    variable previewTimer ""
    variable columns {
        cid {Current ID} 76 center current_comp {Current Component} 147 left
        current_prop {Current Property} 130 left current_mat {Current Material} 130 left current_card {Current Card} 87 center
        csv_comp {CSV Component} 138 left csv_prop {CSV Property} 128 left
        csv_mat {CSV Material} 123 left csv_card {CSV Card} 80 center
        id_match Match 82 center status Status 165 left
    }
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
    set seen [dict create]
    foreach item $used {dict set seen [string tolower $item] 1}
    set name $base;set index 1
    while {[dict exists $seen [string tolower $name]]} {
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
proc ::comp_mat_csv::report {{progress ""}} {
    model_guard
    variable header
    lassign [read_model_entities] cs ps ms
    set records {};set fieldsCache {}
    set total [dict size $cs]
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
        dict set records $cid [concat [list $cid [dict get $c name] $pid $proph $propCard $thi $mid $matName $matCard $status] $materialFields [list ""]]
        if {$progress ne ""} {{*}$progress "Reading model" 0 90 [dict size $records] $total}
    }
    return $records
}
proc ::comp_mat_csv::export_to {path {progress ""}} {
    variable header
    set records [report $progress]
    if {![dict size $records]} {error "There are no Components to export"}
    set tmp "$path.[pid].[clock clicks].tmp"
    set stream [::open $tmp {WRONLY CREAT EXCL}]
    set written 0
    set total [dict size $records]
    set code [catch {
        fconfigure $stream -encoding utf-8 -translation crlf
        puts $stream "\ufeff[join $header ,]"
        dict for {id row} $records {
            set output {}
            foreach value $row {lappend output [csv_field $value]}
            puts $stream [join $output ,]
            if {$progress ne ""} {{*}$progress "Writing CSV" 90 99 [incr written] $total}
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
    set incoming [string tolower [lindex $csv 0]]
    set oldHeader [lrange $header 0 end-1]
    set alternate [concat $oldHeader Target_Comp_ID]
    if {$incoming ne [string tolower $header] && $incoming ne [string tolower $oldHeader] && $incoming ne [string tolower $alternate]} {
        error "Use a Component Materials CSV with its original header."
    }
    set explicit [expr {[llength [lindex $csv 0]] == [llength $header]}]
    set result {};set line 1
    foreach row [lrange $csv 1 end] {
        incr line
        lassign $row id from propId propName propCard thi matId name matCard status
        set id [string trim $id];set name [string trim $name];set thi [string trim $thi]
        if {[string trim $propName] eq ""} {set propName ""}
        if {[llength $row] != [llength [lindex $csv 0]] || ![regexp {^[1-9][0-9]{0,9}$} $id]} {error "Row $line: invalid source Component ID or column count"}
        set target $id
        if {$explicit} {
            set value [string trim [lindex $row end]]
            if {$value ne ""} {
                if {![regexp {^[1-9][0-9]{0,9}$} $value]} {error "Row $line: Current_Comp_ID must be a positive ID or blank"}
                set target $value
            }
        }
        if {[dict exists $result $target]} {
            dict set result $target issue "Duplicate target ID"
            set oldSource [dict get $result $target source_id]
            dict set result $target source_id "$oldSource, $id"
            continue
        }
        set values {};set issue ""
        foreach label [lrange $oldHeader 10 end] value [lrange $row 10 19] {dict set values $label [string trim $value]}
        if {$status eq "UNASSIGN"} {
            set issue "UNASSIGN in CSV"
        } elseif {$status ne "ASSIGNED"} {
            set issue "Source not transferable"
        }
        dict set result $target [dict create source_id $id from $from name $name prop_name $propName prop_card $propCard mat_card $matCard fields $values thi $thi issue $issue]
    }
    if {![dict size $result]} {error "CSV has no Component rows"}
    return $result
}
# Independent rename plan: even UNASSIGN rows may transfer the name. Invalid/ambiguous
# mappings and name conflicts are per-row skips, never blockers for material assignment.
proc ::comp_mat_csv::name_plan {records comps} {
    set plan {};set status {};set owners {};set wants {};set dependents {}
    dict for {id comp} $comps {dict lappend owners [string tolower [dict get $comp name]] $id}
    dict for {id record} $records {
        if {![dict exists $comps $id]} {continue}
        if {[dict get $record issue] eq "Duplicate target ID"} {dict set status $id "Name: duplicate ID";continue}
        set old [dict get $comps $id name]
        set new [dict get $record from]
        if {[string trim $new] eq "" || [regexp {[[:cntrl:]]} $new]} {dict set status $id "Name: invalid";continue}
        if {$old eq $new} {dict set status $id "Name OK";continue}
        dict set plan $id [list $old $new]
        dict lappend wants [string tolower $new] $id
    }
    dict for {key ids} $wants {
        if {[llength $ids] < 2} {continue}
        foreach id $ids {
            dict unset plan $id
            dict set status $id "Name: duplicate CSV name"
        }
    }
    # A requested name may be occupied by another Component that will itself be renamed.
    # Remove blocked chains without affecting unrelated rows. Swaps and cycles are legal.
    set rejected {}
    dict for {id names} $plan {
        set key [string tolower [lindex $names 1]]
        if {![dict exists $owners $key]} {continue}
        foreach owner [dict get $owners $key] {
            if {$owner eq $id} {continue}
            if {![dict exists $plan $owner]} {lappend rejected $id;break}
            dict lappend dependents $owner $id
        }
    }
    for {set i 0} {$i < [llength $rejected]} {incr i} {
        set id [lindex $rejected $i]
        if {![dict exists $plan $id]} {continue}
        dict unset plan $id
        dict set status $id "Name: already in use"
        if {[dict exists $dependents $id]} {lappend rejected {*}[dict get $dependents $id]}
    }
    dict for {id names} $plan {dict set status $id "Name ready"}
    return [list $plan $status]
}
# Compute collision-free writes. Only old names needed by another rename (including
# case-only changes) pass through temporary names; unrelated names use one write.
proc ::comp_mat_csv::name_writes {plan comps} {
    set used {};set desired {};set first {};set last {}
    dict for {id comp} $comps {dict set used [string tolower [dict get $comp name]] 1}
    dict for {id names} $plan {
        set key [string tolower [lindex $names 1]]
        dict set used $key 1;dict set desired $key 1
    }
    dict for {id names} $plan {
        lassign $names old new
        set current $old
        if {[dict exists $desired [string tolower $old]]} {
            set tmp "__CMT_tmp_$id";set i 0
            while {[dict exists $used [string tolower $tmp]]} {set tmp "__CMT_tmp_${id}_[incr i]"}
            dict set used [string tolower $tmp] 1
            lappend first [list comps $id name $old $tmp]
            set current $tmp
        }
        lappend last [list comps $id name $current $new]
    }
    return [concat $first $last]
}
proc ::comp_mat_csv::selected_material {entry oldMid} {
    variable transfer
    if {(!$transfer(matName) || !$transfer(matValues)) &&
        (!$oldMid || [hm_getvalue mats id=$oldMid dataname=cardimage] ne "MAT1")} {
        error "Skipped: no target MAT1 assignment"
    }
    if {$transfer(matName)} {
        set name [dict get $entry name]
        if {$name eq "" || [regexp {[[:cntrl:]]} $name]} {error "Invalid CSV Material name"}
    } else {
        set name [hm_getvalue mats id=$oldMid dataname=name]
    }
    if {$transfer(matValues)} {
        if {![string equal -nocase [dict get $entry mat_card] MAT1]} {error "CSV material card is not MAT1"}
        set values [dict get $entry fields]
        if {[catch {numeric_key $values}]} {error "Invalid MAT1 number"}
        if {[dict get $values E] eq "" && [dict get $values G] eq "" && [dict get $values NU] eq ""} {error "MAT1 has no elastic constants"}
        # Preserve the safety checks for a target MAT1 with extra solver references.
        if {!$transfer(matName)} {material_fields $oldMid}
    } else {
        set values [material_fields $oldMid]
    }
    return [dict replace $entry name $name fields $values]
}
proc ::comp_mat_csv::target_plan {records {progress ""}} {
    model_guard
    lassign [read_model_entities] comps props materials
    variable applyNames
    variable transfer
    set changeMaterial [expr {$transfer(matName) || $transfer(matValues)}]
    set fullMaterial [expr {$transfer(matName) && $transfer(matValues)}]
    set names {};set nameStatus {}
    if {$applyNames} {lassign [name_plan $records $comps] names nameStatus}
    set usage {};set byName {};set variants {};set propInfo {}
    dict for {id comp} $comps {dict incr usage [dict get $comp property]}
    set usedPropNames {}
    dict for {id prop} $props {
        if {$id > 0} {lappend usedPropNames [dict get $prop name]}
    }
    dict for {id name} $materials {
        if {$id <= 0} {continue}
        set key [string tolower $name]
        dict lappend byName $key $id
        if {[regexp {^(.+)\([1-9][0-9]*\)$} $key -> base]} {dict lappend variants $base $id}
    }
    set plan {};set mats {};set make {};set rows {};set cache {};set skipped 0;set missing 0;set unassigned 0;set checks 0
    set ids [lsort -unique -integer [concat [dict keys $comps] [dict keys $records]]]
    set total [llength $ids]
    set checked 0
    foreach id $ids {
        set target "";set card "";set propName "";set thi "";set actual "";set pid 0
        if {[dict exists $comps $id]} {
            set target [dict get $comps $id name]
            set pid [dict get $comps $id property]
            if {$pid > 0} {
                set propName [dict get $props $pid name]
                if {![dict exists $propInfo $pid]} {
                    set pCard [hm_getvalue props id=$pid dataname=cardimage]
                    set pMat ""
                    set mid [dict get $props $pid material]
                    if {$mid > 0 && [dict exists $materials $mid]} {set pMat [dict get $materials $mid]}
                    set pThi ""
                    if {$pCard eq "PSHELL"} {set pThi [data_value props $pid 95 THI PSHELL [list PSHELL [hm_attributelist props $pid id -byid]]]}
                    dict set propInfo $pid [list $pCard $pMat $pThi]
                }
                lassign [dict get $propInfo $pid] card actual thi
            }
        }
        set state "Not in CSV"
        if {[dict exists $records $id]} {
            set entry [dict get $records $id]
            if {[catch {
                if {![dict exists $comps $id]} {
                    incr missing
                    error "Skipped: no ID match"
                }
                if {[dict get $entry issue] ne ""} {error [dict get $entry issue]}
                set wantsPropName [expr {$transfer(propName) && [dict get $entry prop_name] ne ""}]
                set wantsThickness [expr {$transfer(thickness) && [dict get $entry thi] ne ""}]
                if {!$changeMaterial && !$wantsPropName && !$wantsThickness} {
                    set state "No selected values"
                } else {
                    set elems [hm_getvalue comps id=$id dataname=elements]
                    set wantCard [csv_card [element_values $elems config]]
                    foreach value [element_values $elems propertyid] {if {$value != $pid} {error "Element Property override"}}
                    if {!$fullMaterial && ($pid == 0 || $card ne $wantCard)} {error "Skipped: no compatible target Property"}
                    set oldMid [dict get $props $pid material]
                    set desired "";set refs {}
                    if {$wantCard eq "PSHELL"} {
                        if {$wantsThickness} {
                            set desired [dict get $entry thi]
                            if {![positive_thickness $desired]} {error "THI must be positive or blank"}
                        }
                        if {$card eq "PSHELL"} {
                            if {[hm_getvalue props id=$pid dataname=MID1_blank] != 0} {error "PSHELL MID1 is disabled"}
                            set refs [shell_refs $pid $oldMid]
                        }
                    }
                    if {$changeMaterial} {
                        set material [selected_material $entry $oldMid]
                        set lower [string tolower [dict get $material name]]
                        set sig [numeric_key [dict get $material fields]]
                        set key [list csv $lower $sig]
                        if {![dict exists $cache $key]} {
                            set matches {}
                            if {[dict exists $byName $lower]} {set matches [dict get $byName $lower]}
                            if {[dict exists $variants $lower]} {lappend matches {*}[dict get $variants $lower]}
                            set found 0
                            foreach candidate $matches {
                                if {![catch {numeric_key [material_fields $candidate]} same] && $same eq $sig} {set found $candidate;break}
                            }
                            dict set cache $key $found
                        }
                        set found [dict get $cache $key]
                    } else {
                        set material {}
                        set key [list keep $oldMid]
                        set found $oldMid
                    }
                    set checkT [expr {$wantCard eq "PSHELL" && $desired eq "" && ![positive_thickness $thi]}]
                    set reuse [expr {(!$changeMaterial || $found) && $pid && $card eq $wantCard && $oldMid == $found &&
                        (!$fullMaterial || [dict get $usage $pid] == 1) && ($desired eq "" || ($thi ne "" && [decimal_equal $desired $thi]))}]
                    set requestedName ""
                    if {$wantsPropName} {
                        set requestedName [dict get $entry prop_name]
                        if {[regexp {[[:cntrl:]]} $requestedName]} {error "Invalid CSV Property name"}
                    } elseif {!$transfer(propName) && $pid && $card eq $wantCard} {
                        set requestedName $propName
                    }
                    set plannedName ""
                    if {$requestedName ne "" && $reuse} {
                        set currentName [dict get $props $pid name]
                        set index [lsearch -exact $usedPropNames $currentName]
                        set otherNames [lreplace $usedPropNames $index $index]
                        set plannedName [next_name $requestedName $otherNames]
                        set reuse [expr {$currentName eq $plannedName}]
                    }
                    if {$reuse} {
                        set state "Already assigned"
                        if {$checkT} {append state "; check THI"}
                    } else {
                        set baseName $requestedName
                        if {$baseName eq ""} {set baseName [format "CSV_%s_%s" $wantCard $id]}
                        set plannedName [next_name $baseName $usedPropNames]
                        lappend usedPropNames $plannedName
                        dict set plan $id [list $pid $wantCard $elems $key $refs $desired $plannedName]
                        dict set mats $key $found
                        dict set make $key $material
                        set state "Ready"
                        if {$wantCard ne [dict get $entry prop_card]} {append state "; applies $wantCard"}
                        if {$checkT} {incr checks;append state "; check THI"}
                    }
                    if {$requestedName ne "" && $requestedName ne $plannedName} {append state "; Property: $plannedName"}
                }
            } why]} {incr skipped;set state $why}
        }
        if {$actual eq "" && $target ne "" && ![dict exists $plan $id]} {
            incr unassigned
            if {$state ne "UNASSIGN in CSV"} {set state "UNASSIGN: $state"} else {set state UNASSIGN}
        }
        if {[dict exists $nameStatus $id]} {append state " | " [dict get $nameStatus $id]}
        dict set rows $id [list $target $propName $actual $card $state]
        if {$progress ne ""} {{*}$progress [incr checked] $total}
    }
    return [dict create plan $plan mats $mats make $make rows $rows skipped $skipped missing $missing unassigned $unassigned checks $checks names $names nameStatus $nameStatus]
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

proc ::comp_mat_csv::decimal_equal {a b} {
    if {$a eq "" || $b eq ""} {return [expr {$a eq $b}]}
    set da [::comp_mat_csv::decimal $a]
    set db [::comp_mat_csv::decimal $b]
    if {$da eq $db} {return 1}
    set va [expr {double([string trim $a])}]
    set vb [expr {double([string trim $b])}]
    set scale [expr {abs($va) > abs($vb) ? abs($va) : abs($vb)}]
    set tol [expr {$scale * 1e-12 > 1e-30 ? $scale * 1e-12 : 1e-30}]
    return [expr {abs($va - $vb) <= $tol}]
}

proc ::comp_mat_csv::numeric_keys_match {expected actual} {
    variable fields
    foreach {label attr} $fields {
        if {![::comp_mat_csv::decimal_equal [dict get $expected $label] [dict get $actual $label]]} {return 0}
    }
    return 1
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
    if {$reverse} {set value $old} else {set value $target}
    *setvalue $kind id=$id $field=$value
    set actual [hm_getvalue $kind id=$id dataname=$field]
    if {$field eq "name"} {
        if {$actual ne $value} {error "Native name readback failed: $kind $id"}
    } elseif {$actual != $value} {error "Native readback failed: $kind $id $field"}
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
    if {![::comp_mat_csv::numeric_keys_match $values [material_fields $mid]]} {error "MAT1 $mid parameters differ from the CSV"}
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

proc ::comp_mat_csv::apply_native {plan mats transfer {names {}} {progress ""}} {
    set before [::comp_mat_csv::read_model_entities];set physical [::comp_mat_csv::material_snapshot]
    lassign $before c0 p0 m0
    # Confirm current old names before performing any writes, also for programmatic calls.
    dict for {id pair} $names {
        if {![dict exists $c0 $id] || [dict get $c0 $id name] ne [lindex $pair 0]} {error "Component $id name changed; refresh preview"}
    }
    set renameWrites [name_writes $names $c0]
    set materialCount [dict size $mats]
    set assignmentCount [dict size $plan]
    set renameCount [llength $renameWrites]
    set units [expr {$materialCount + $assignmentCount + $renameCount}]
    set done 0
    set savedProps {};set used {}
    dict for {id data} $p0 {
        if {$id > 0} {lappend used [dict get $data name]}
    }
    dict for {cid row} $plan {
        set old [lindex $row 0]
        if {$old && ![dict exists $savedProps $old]} {dict set savedProps $old [::comp_mat_csv::property_content $old]}
    }
    set marks [hm_getmarkall 1];set madeM {};set madeP {};set writes {};set assigned {}
    ::comp_mat_csv::history_begin "Assign CSV Materials to Components"
    set phase "resolve Materials"
    set code [catch {
        set usedMats [dict values $m0]
        dict for {name mid} $mats {
            if {!$mid && [lindex $name 0] ne "keep"} {
                set data [dict get $transfer $name]
                set phase "create Material [dict get $data name] from CSV"
                set target [next_name [dict get $data name] $usedMats]
                *createentity mats cardimage=MAT1 name=$target
                set mid [hm_latestentityid mats]
                if {$mid <= 0 || [dict exists $m0 $mid] || $mid in $madeM} {error "No new Material for $target"}
                lappend madeM $mid
                if {[hm_getvalue mats id=$mid dataname=name] ne $target} {error "Material name readback differs"}
                lappend usedMats $target
                write_material $mid [dict get $data fields]
                dict set mats $name $mid
            }
            if {$progress ne ""} {
                incr done
                {*}$progress "Resolving Materials ($done/$materialCount)..." [expr {40 + 46.0*$done/$units}]
            }
        }
        dict for {cid row} $plan {
            lassign $row old card elems material shellRefs thi propName
            if {$propName eq ""} {set propName [next_name [format "CSV_%s_%s" $card $cid] $used]}
            set phase "create Property for Component $cid"
            if {[next_name $propName $used] ne $propName} {error "Property name $propName is already in use; refresh preview"}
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
                if {![::comp_mat_csv::decimal_equal [thickness $pid] $thi]} {error "Shell thickness was not accepted on Property $pid"}
            }
            set change [list comps $cid propertyid $old $pid]
            set phase "assign Property $pid to Component $cid"
            lappend writes $change
            ::comp_mat_csv::write_value $change 0
            foreach actual [::comp_mat_csv::element_values $elems propertyid] {if {$actual != $pid} {error "Element Property differs on Component $cid"}}
            dict set assigned $cid [list $pid $mid]
            if {$progress ne ""} {
                incr done
                {*}$progress "Applying assignments ([dict size $assigned]/$assignmentCount)..." [expr {40 + 46.0*$done/$units}]
            }
        }
        foreach change $renameWrites {
            set phase "rename Component [lindex $change 1]"
            lappend writes $change
            ::comp_mat_csv::write_value $change 0
            if {$progress ne ""} {
                incr done
                {*}$progress "Applying names ([expr {$done-$materialCount-$assignmentCount}]/$renameCount)..." [expr {40 + 46.0*$done/$units}]
            }
        }
        set phase "verify model readback"
        if {$progress ne ""} {{*}$progress "Verifying assignments..." 86 1}
        set after [::comp_mat_csv::read_model_entities]
        lassign $after c1 p1 m1
        dict for {cid item} $assigned {dict set c1 $cid property [dict get $c0 $cid property]}
        dict for {cid pair} $names {
            if {[dict get $c1 $cid name] ne [lindex $pair 1]} {error "Component $cid final name differs from CSV"}
            dict set c1 $cid name [dict get $c0 $cid name]
        }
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
        if {$progress ne ""} {catch {{*}$progress "Restoring assignments..." "" 1}}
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
    return [list $assigned $madeM [dict keys $names]]
}


# Read-only HWTK table, the same native control used in Material Manager's Components list.
proc ::comp_mat_csv::make_table {w} {
    variable columns
    variable sortColumn ""
    variable sortOrder -increasing
    if {![llength [info commands ::hwtk::treectrl]]} {package require hwtk}
    hwtk::treectrl $w -showroot no -showlines false -selectmode extended -stripes false
    set raw [$w component treectrl]
    set ::comp_mat_csv::gridStyled 0
    $raw configure -font TkDefaultFont -background white -showbuttons 0
    catch {$raw element configure rectangle -fill [list GMouseover {enabled selected} GMouseover {enabled MOUSEOVER}]}
    catch {$raw element configure rectoutline -outline [list #b8d6fb {enabled MOUSEOVER}]}
    $raw element create csv_grid rect -outline #c8c8c8 -outlinewidth 1 -open nw
    $raw element create csv_current_band rect -fill #f1f6fd -outlinewidth 0
    $raw element create csv_source_band rect -fill #fbf6ec -outlinewidth 0
    foreach state {csv_matched csv_existing csv_applied} {$raw state define $state}
    $raw element create csv_status_fill rect -fill {#d9efda csv_applied #dbe9fa csv_existing #fff0ce csv_matched} -outlinewidth 0
    foreach {key label width align} $columns {
        $w element create $key str -editable 0
        $w column create $key -text $label -elements [list $key] -width $width -justify center -itemjustify $align -sort false
        $raw column configure [$w column id $key] -width $width -minwidth 36 -resize yes -button yes -squeeze no -expand no
    }
    $raw notify bind $raw <Header-invoke> [list ::comp_mat_csv::sort_column $raw %C]
    bind $raw <ButtonPress-1> [list ::comp_mat_csv::table_sensitive $w]
}
proc ::comp_mat_csv::sort_column {raw column} {
    variable sortColumn
    variable sortOrder
    if {$column ni [$raw column list]} {return}
    if {$sortColumn ne "" && $sortColumn ne $column} {$raw column configure $sortColumn -arrow none}
    set sortOrder [expr {$sortColumn eq $column && $sortOrder eq "-increasing" ? "-decreasing" : "-increasing"}]
    set sortColumn $column
    $raw item sort root $sortOrder -column $column -dictionary
    $raw column configure $column -arrow [expr {$sortOrder eq "-increasing" ? "up" : "down"}]
}
proc ::comp_mat_csv::table_sensitive {table} {
    set raw [$table component treectrl]
    set first [lindex [$raw item children root] 0]
    if {$first eq ""} {return}
    set columns {}
    foreach col [$table column list] {
        set native [$table column id $col];set style [$raw item style set $first $native]
        if {$style ne ""} {lappend columns [concat [list $native $style] [$raw style elements $style]]}
    }
    catch {::TreeCtrl::SetSensitive $raw $columns}
}
proc ::comp_mat_csv::table_insert {table vals state} {
    variable columns
    set item [$table item create -parent 0 -values $vals]
    set raw [$table component treectrl]
    if {!$::comp_mat_csv::gridStyled} {
        foreach {col label width align} $columns {
            set style [$raw item style set $item [$table column id $col]]
            if {$style eq ""} {continue}
            set elems [$raw style elements $style]
            if {"csv_grid" in $elems} {continue}
            set pos [expr {[lsearch -exact $elems rectoutline] + 1}]
            set styled [linsert $elems $pos csv_grid]
            set fill ""
            if {$col eq "status"} {
                set pos [expr {[lsearch -exact $styled rectangle] + 1}]
                set fill csv_status_fill
            } elseif {$col eq "cid" || [string match current_* $col]} {
                set pos 0
                set fill csv_current_band
            } elseif {[string match csv_* $col]} {
                set pos 0
                set fill csv_source_band
            }
            if {$fill ne ""} {set styled [linsert $styled $pos $fill]}
            $raw style elements $style $styled
            if {$fill ne ""} {$raw style layout $style $fill -union $elems -iexpand xy -detach yes}
            $raw style layout $style csv_grid -union $elems -iexpand xy -detach yes
        }
        set ::comp_mat_csv::gridStyled 1
    }
    if {$state ne ""} {$raw item state forcolumn $item [$table column id status] $state}
    return $item
}
proc ::comp_mat_csv::draw {{preview ""} {applied {}}} {
    variable win
    variable data
    variable saved
    variable summary
    variable previewTimer
    variable sortColumn
    variable sortOrder
    if {$previewTimer ne ""} {
        after cancel $previewTimer
        set previewTimer ""
    }
    if {$preview eq ""} {set preview [target_plan $data]}
    set saved [list [hm_info currentfile] $preview]
    set p $preview
    set tree $win.body.tree
    foreach row [$tree item children 0] {$tree item delete $row}
    set count [dict size [dict get $p plan]]
    set renameCount [dict size [dict get $p names]]
    set matched 0;set missing 0
    dict for {id row} [dict get $p rows] {
        lassign $row target currentProp currentMat currentCard status
        set match "-";set cellState "";set sourceName "";set sourceProp "";set sourceMat "";set sourceCard ""
        if {[dict exists $data $id]} {
            set record [dict get $data $id]
            set sourceName [dict get $record from]
            set sourceProp [dict get $record prop_name]
            set sourceMat [dict get $record name]
            set sourceCard [dict get $record prop_card]
            if {$target ne ""} {
                set match "ID match"
                incr matched
                if {[dict exists $applied $id]} {
                    set cellState csv_applied
                    set status [dict get $applied $id]
                } elseif {[string match {Already assigned*} $status]} {
                    set cellState csv_existing
                } else {
                    set cellState csv_matched
                }
            } else {
                set match "Not found"
                incr missing
            }
        }
        table_insert $tree [list cid $id current_comp $target current_prop $currentProp current_mat $currentMat current_card $currentCard csv_comp $sourceName csv_prop $sourceProp csv_mat $sourceMat csv_card $sourceCard id_match $match status $status] $cellState
    }
    if {$sortColumn ne ""} {
        set raw [$tree component treectrl]
        $raw item sort root $sortOrder -column $sortColumn -dictionary
    }
    set summary "$count ready  |  [dict get $p unassigned] UNASSIGN  |  [dict get $p skipped] CSV rows skipped"
    if {[dict size $data]} {
        set summary "Preview: $matched matched | $count ready"
        if {$missing} {append summary " | $missing skipped"}
    } else {append summary "  |  Export A or import CSV in B"}
    if {$::comp_mat_csv::applyNames && [dict size $data]} {append summary " | $renameCount names ready"}
    if {$count || $renameCount} {append summary " | Not applied"}
    if {[dict size $data] && !$count && !$renameCount} {append summary " | No changes queued"}
    $win.tools.apply configure -state [expr {$count || $renameCount ? "normal" : "disabled"}]
}
proc ::comp_mat_csv::selection_changed {} {
    variable win
    variable data
    variable summary
    variable previewTimer
    if {![dict size $data]} {return}
    if {$previewTimer ne ""} {after cancel $previewTimer}
    set summary "Updating preview..."
    $win.tools.apply configure -state disabled
    set previewTimer [after 250 [list ::comp_mat_csv::run ::comp_mat_csv::draw]]
}
proc ::comp_mat_csv::progress_start {message} {
    variable win
    variable progressPaint 0
    $win.feedback.progress configure -value 0
    grid configure $win.feedback.note -column 1 -columnspan 1
    grid $win.feedback.progress -row 0 -column 0 -sticky w -padx {0 10}
    progress_paint $message 0 1
}
proc ::comp_mat_csv::progress_stop {} {
    variable win
    grid remove $win.feedback.progress
    grid configure $win.feedback.note -column 0 -columnspan 2
}
proc ::comp_mat_csv::progress_paint {message value {force 0}} {
    variable win
    variable summary
    variable progressPaint
    set now [clock milliseconds]
    if {!$force && $now - $progressPaint < 80} {return}
    set progressPaint $now
    set summary $message
    if {$value ne ""} {$win.feedback.progress configure -value $value}
    # Paint the preview without dispatching input or another CAE action.
    update idletasks
}
proc ::comp_mat_csv::progress_range {label start end checked total} {
    progress_paint "$label ($checked/$total)..." [expr {$start + ($end-$start)*1.0*$checked/$total}] [expr {$checked == $total}]
}
proc ::comp_mat_csv::import_progress {checked total} {
    progress_range "Checking Component IDs" 0 100 $checked $total
}
proc ::comp_mat_csv::load_file {path} {
    variable win
    variable data
    variable summary
    set previousSummary $summary
    set previousApply [$win.tools.apply cget -state]
    $win.tools.apply configure -state disabled
    progress_start "Reading CSV..."
    set rendering 0
    set failed [catch {
        update idletasks
        if {[file size $path] > 16777216} {error "CSV exceeds 16 MB"}
        set f [::open $path rb]
        set readError [catch {read $f} bytes readOptions]
        ::close $f
        if {$readError} {return -options $readOptions $bytes}
        set candidate [parse [decode_text $bytes]]
        set summary "Checking Component IDs..."
        update idletasks
        set preview [target_plan $candidate [list ::comp_mat_csv::import_progress]]
        set summary "Drawing preview..."
        update idletasks
        set rendering 1
        set data $candidate
        draw $preview
    } problem options]
    progress_stop
    if {$failed} {
        if {$rendering} {
            set summary "Preview could not be displayed. Refresh before applying."
            $win.tools.apply configure -state disabled
        } else {
            set summary $previousSummary
            $win.tools.apply configure -state $previousApply
        }
        return -options $options $problem
    }
}
proc ::comp_mat_csv::export_dialog {} {
    variable win
    variable summary
    set file [tk_getSaveFile -parent $win -title "Export Component Materials" -initialfile component_materials.csv -defaultextension .csv -filetypes {{{CSV files} {.csv}}}]
    if {$file eq ""} {return}
    set previousSummary $summary
    set previousApply [$win.tools.apply cget -state]
    $win.tools.apply configure -state disabled
    progress_start "Reading model..."
    set failed [catch {
        set count [export_to $file [list ::comp_mat_csv::progress_range]]
        progress_paint "Export complete" 100 1
    } problem options]
    progress_stop
    $win.tools.apply configure -state $previousApply
    if {$failed} {
        set summary $previousSummary
        return -options $options $problem
    }
    set summary "Exported $count rows"
    if {$previousApply eq "normal"} {append summary " | Not applied"}
}
proc ::comp_mat_csv::import_dialog {} {
    variable win
    set file [tk_getOpenFile -parent $win -title "Import Component Materials" -filetypes {{{CSV files} {.csv}}}]
    if {$file ne ""} {load_file $file}
}
proc ::comp_mat_csv::commit {} {
    variable win
    variable summary
    set previousSummary $summary
    set previousApply [$win.tools.apply cget -state]
    $win.tools.apply configure -state disabled
    progress_start "Checking preview..."
    set failed [catch {commit_preview} result options]
    progress_stop
    if {$failed} {
        set summary "Apply stopped. Refresh the preview."
        $win.tools.apply configure -state disabled
        return -options $options $result
    }
    if {$result eq ""} {
        set summary $previousSummary
        $win.tools.apply configure -state $previousApply
    } else {
        set summary $result
    }
}
proc ::comp_mat_csv::commit_preview {} {
    variable win
    variable data
    variable saved
    variable summary
    variable transfer
    model_guard
    set preview [target_plan $data [list ::comp_mat_csv::progress_range "Checking preview" 0 20]]
    set now [list [hm_info currentfile] $preview]
    if {$now ne $saved} {draw $preview;error "The model changed. Review the updated preview before applying."}
    set p [lindex $now 1];set n [dict size [dict get $p plan]]
    set renameCount [dict size [dict get $p names]]
    if {!$n && !$renameCount} {return}
    set changes {}
    if {$n} {lappend changes "$n assignments"}
    if {$renameCount} {lappend changes "$renameCount name changes"}
    set msg "Apply [join $changes { and }]?"
    if {[dict get $p missing]} {append msg "\n[dict get $p missing] unmatched IDs skipped."}
    if {$n && ($transfer(thickness) || $transfer(matValues))} {append msg "\nCheck that A and B use the same units."}
    if {[dict get $p checks]} {append msg "\nCheck shell thickness before solving."}
    progress_paint "Confirm Apply..." 20 1
    if {[tk_messageBox -parent $win -title "Component Materials" -type yesno -default no -icon question -message $msg] ne "yes"} {return}
    model_guard
    progress_paint "Rechecking model..." 20 1
    set confirmed [target_plan $data [list ::comp_mat_csv::progress_range "Rechecking model" 20 40]]
    if {$now ne [list [hm_info currentfile] $confirmed]} {draw $confirmed;error "The model changed during confirmation. Review the updated preview."}
    progress_paint "Preparing assignments..." 40 1
    lassign [apply_native [dict get $p plan] [dict get $p mats] [dict get $p make] [dict get $p names] [list ::comp_mat_csv::progress_paint]] assignments made renamed
    set applied {}
    foreach id $renamed {dict set applied $id "Name applied"}
    dict for {id assignment} $assignments {
        dict set applied $id "Applied"
    }
    set updated [target_plan $data [list ::comp_mat_csv::progress_range "Updating preview" 86 98]]
    draw $updated $applied
    progress_paint "Apply complete" 100 1
    set summary "Applied: [dict size $assignments] assigned"
    if {[llength $renamed]} {append summary " | [llength $renamed] renamed"}
    if {[dict get $p missing]} {append summary " | [dict get $p missing] skipped"}
    if {[dict get $p checks]} {append summary " | Check thickness"}
    return $summary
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
    variable previewTimer
    if {!$active && [winfo exists $win]} {
        if {$previewTimer ne ""} {after cancel $previewTimer;set previewTimer ""}
        destroy $win
    }
}
proc ::comp_mat_csv::open {} {
    variable win
    variable optionLabels
    package require Tk 8.5
    if {[winfo exists $win]} {raise $win;return}
    toplevel $win
    wm withdraw $win
    set width 1325
    set height 465
    wm title $win "Component Materials"
    wm geometry $win ${width}x${height}
    wm minsize $win 600 290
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
    ttk::frame $win.options -padding {8 0 8 4}
    pack $win.options -side top -fill x
    ttk::checkbutton $win.options.names -text "Component Name" -variable ::comp_mat_csv::applyNames -command ::comp_mat_csv::selection_changed
    pack $win.options.names -side left -padx {0 8}
    foreach {key label} $optionLabels {
        ttk::checkbutton $win.options.$key -text $label -variable ::comp_mat_csv::transfer($key) -command ::comp_mat_csv::selection_changed
        pack $win.options.$key -side left -padx {0 8}
    }
    ttk::frame $win.feedback -padding {8 0 8 4}
    pack $win.feedback -side top -fill x
    ttk::label $win.feedback.note -textvariable ::comp_mat_csv::summary
    grid $win.feedback.note -row 0 -column 0 -columnspan 2 -sticky w
    grid columnconfigure $win.feedback 1 -weight 1
    ttk::progressbar $win.feedback.progress -mode determinate -maximum 100 -length 240
    ttk::frame $win.body -padding {8 0 8 8}
    pack $win.body -fill both -expand 1
    make_table $win.body.tree
    pack $win.body.tree -fill both -expand 1
    run ::comp_mat_csv::draw
    update idletasks
    wm minsize $win [expr {max(600,[winfo reqwidth $win.options])}] 290
    if {[winfo ismapped .]} {
        set x [expr {[winfo rootx .] + ([winfo width .] - $width) / 2}]
        set y [expr {[winfo rooty .] + ([winfo height .] - $height) / 2}]
        wm geometry $win "+$x+$y"
    } else {
        ::tk::PlaceWindow $win
    }
    wm deiconify $win
    update idletasks
    if {[winfo ismapped .] && [catch {
        package require twapi
        set child [list [expr {[wm frame $win]}] HWND]
        set host [list [expr {[wm frame .]}] HWND]
        twapi::SetWindowLongPtr $child -8 [lindex $host 0]
        if {[twapi::get_owner_window $child] ne $host} {error "HyperMesh window ownership was not set"}
    }]} {wm transient $win .}
}
if {[llength [info commands hm_entitylist]]} {after idle ::comp_mat_csv::open}

