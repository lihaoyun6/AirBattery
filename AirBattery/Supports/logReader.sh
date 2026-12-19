IFS=$'\n'
if [ "x$1" = "xmac" ]; then
    # Tightened predicate with correct precedence and reduced scope
    PRED='subsystem == "com.apple.bluetooth" AND (category == "CBStackDeviceMonitor" OR category == "Server.GATT" OR category == "CBPowerSource") AND (eventMessage CONTAINS "Battery" OR eventMessage CONTAINS "statedump: 0x001A" OR eventMessage CONTAINS "statedump: 0x001D")'

    # Prefer START_TS (absolute time) if provided; otherwise fall back to a short --last window ($2)
    # Pass --style compact --info as separate arguments because IFS is set to newline above.
    if [ -n "$START_TS" ]; then
        NORM_START_TS=$(printf '%s' "$START_TS" | sed -E 's/[[:space:]]+([+-][0-9]{2}):?([0-9]{2})$/\1\2/; s/[[:space:]]+Z$/+0000/; s/([+-][0-9]{2}):([0-9]{2})$/\1\2/; s/Z$/+0000/')
        data=$(/usr/bin/nice -n 19 /usr/bin/log show --style compact --info --predicate "$PRED" --start "$NORM_START_TS")
    else
        WINDOW="${2:-10m}"
        data=$(/usr/bin/nice -n 19 /usr/bin/log show --style compact --info --predicate "$PRED" --last "$WINDOW")
    fi

    btData=""
    btDataLoaded=0
    load_bt_data() {
        if [ "$btDataLoaded" -eq 0 ]; then
            btData=$(/usr/sbin/system_profiler SPBluetoothDataType 2>/dev/null)
            btDataLoaded=1
        fi
    }

    #data=`log show --process bluetoothd --info --last $1|grep -E "com.apple.bluetooth:Server.GATT.*statedump|com.apple.bluetooth:CBStackDeviceMonitor.*Battery"`
    for i in `echo "$data"|grep "Battery"|grep -v "CBPowerSource"|grep -iv "VID 0x004C"`
    do
        time=`echo $i|awk '{print $1"T"$2}'`
        name=`echo $i|grep -o ", Nm '.*', PID"|sed "s/, Nm '//g;s/', PID//g"`
        type=`echo $i|grep -o ", DvT [A-z]*"|sed "s/, DvT //g"`
        batt=`echo $i|grep -o ", Battery M [+-]*[0-9]*%"|grep -o "\d*"`
        stat=`echo $i|grep -o ", Battery M [+-]*[0-9]*%"|grep -Eo "\+|\-"`
        mac=`echo $i|grep -o ", BDA [A-z0-9:]*"|sed "s/, BDA //g"`
        vid=`echo $i|grep -o ", VID 0x[A-z0-9]*"|sed "s/, VID //g"`
        pid=`echo $i|grep -o ", PID 0x[A-z0-9]*"|sed "s/, PID //g"`
        if [ "x$batt" != "x" ]; then
            echo "{\"time\": \"$time\", \"vid\": \"$vid\", \"pid\": \"$pid\", \"type\": \"$type\", \"mac\": \"$mac\", \"name\": \"$name\", \"level\": $batt, \"status\": \"$stat\"}"
        fi
    done

    # Parse CBPowerSource logs (third-party BLE peripherals on newer macOS)
    cbData=$(printf '%s\n' "$data" | grep "CBPowerSource" | grep "Battery" | grep -iv "VID 0x004C")
    if [ -n "$cbData" ]; then
        load_bt_data
        /usr/bin/awk '
            function trim(s) {
                sub(/^[[:space:]]+/, "", s)
                sub(/[[:space:]]+$/, "", s)
                return s
            }
            function leading_spaces(s,    n) {
                match(s, /^ */)
                return RLENGTH
            }
            function json_escape(s) {
                gsub(/\\/, "\\\\", s)
                gsub(/"/, "\\\"", s)
                gsub(/\r/, "\\r", s)
                gsub(/\n/, "\\n", s)
                gsub(/\t/, "\\t", s)
                return s
            }
            function flush_dev(    mac_key, vid_l, pid_l, name_l) {
                if (d_addr == "") return
                mac_key = d_addr
                if (d_name != "") {
                    name_l = tolower(d_name)
                    if (!(name_l in mac_by_name)) {
                        mac_by_name[name_l] = mac_key
                    }
                }
                if (d_vid != "" && d_pid != "") {
                    vid_l = tolower(d_vid)
                    pid_l = tolower(d_pid)
                    if (d_name != "" && !((vid_l ":" pid_l ":" tolower(d_name)) in mac_by_vpn)) {
                        mac_by_vpn[vid_l ":" pid_l ":" tolower(d_name)] = mac_key
                    }
                    if (!((vid_l ":" pid_l) in mac_by_vp)) {
                        mac_by_vp[vid_l ":" pid_l] = mac_key
                    }
                }
                if (d_type != "" && !(mac_key in type_by_mac)) {
                    type_by_mac[mac_key] = d_type
                }
                if (d_vid != "" && !(mac_key in vid_by_mac)) {
                    vid_by_mac[mac_key] = d_vid
                }
                if (d_pid != "" && !(mac_key in pid_by_mac)) {
                    pid_by_mac[mac_key] = d_pid
                }
                d_name = ""
                d_addr = ""
                d_vid = ""
                d_pid = ""
                d_type = ""
            }
            function extract_name(line,    pos, rest, best, idx, k, n, delims) {
                pos = index(line, "Nm \047")
                if (pos == 0) return ""
                rest = substr(line, pos + 4)
                n = split("\047, SID |\047, AcCa |\047, AcID |\047, GID |\047, PaID |\047, PID |\047, VID |\047, VIDSrc |\047, Type |\047, TPT |\047, CF |\047, IF |\047, Present |\047, MaxC |\047, Battery ", delims, "|")
                best = 0
                for (k = 1; k <= n; k++) {
                    idx = index(rest, delims[k])
                    if (idx > 0 && (best == 0 || idx < best)) {
                        best = idx
                    }
                }
                if (best > 0) {
                    return substr(rest, 1, best - 1)
                }
                idx = index(rest, "\047, ")
                if (idx > 0) {
                    return substr(rest, 1, idx - 1)
                }
                idx = index(rest, "\047")
                if (idx > 0) {
                    return substr(rest, 1, idx - 1)
                }
                return ""
            }

            NR == FNR {
                line = $0
                sub(/\r$/, "", line)
                trimmed = trim(line)
                if (trimmed == "") next
                ind = leading_spaces(line)

                if (trimmed == "Bluetooth Controller:") {
                    flush_dev()
                    section = "controller"
                    sec_indent = ind
                    dev_indent = 0
                    next
                }
                if (trimmed == "Connected:") {
                    flush_dev()
                    section = "connected"
                    sec_indent = ind
                    dev_indent = 0
                    next
                }
                if (trimmed == "Not Connected:") {
                    flush_dev()
                    section = "not_connected"
                    sec_indent = ind
                    dev_indent = 0
                    next
                }
                if (section != "connected") next

                if (ind <= sec_indent && trimmed ~ /:$/) {
                    flush_dev()
                    section = "other"
                    next
                }
                if (ind > sec_indent && trimmed ~ /:$/) {
                    if (dev_indent == 0 || ind == dev_indent) {
                        flush_dev()
                        dev_indent = ind
                        d_name = substr(trimmed, 1, length(trimmed) - 1)
                        next
                    }
                }
                if (dev_indent > 0 && ind > dev_indent) {
                    if (trimmed ~ /^Address:/) {
                        val = trim(substr(trimmed, 9))
                        gsub(/-/, ":", val)
                        d_addr = toupper(val)
                    } else if (trimmed ~ /^Vendor ID:/) {
                        val = substr(trimmed, 11)
                        if (match(val, /0[xX][0-9A-Fa-f]+/)) {
                            d_vid = "0x" substr(val, RSTART + 2, RLENGTH - 2)
                        }
                    } else if (trimmed ~ /^Product ID:/) {
                        val = substr(trimmed, 12)
                        if (match(val, /0[xX][0-9A-Fa-f]+/)) {
                            d_pid = "0x" substr(val, RSTART + 2, RLENGTH - 2)
                        }
                    } else if (trimmed ~ /^Minor Type:/) {
                        d_type = trim(substr(trimmed, 12))
                    }
                }
                next
            }

            {
                if (!file2_started) {
                    flush_dev()
                    file2_started = 1
                }
                line = $0
                sub(/\r$/, "", line)
                lline = tolower(line)

                # Skip absent power sources and Apple devices
                if (lline ~ /, present no([^a-z]|$)/) next
                if (lline ~ /[, ]vid 0x004c([^0-9a-f]|$)/) next

                # Extract Battery [+-]?([0-9]+)%
                if (!match(line, /, Battery [+-]?[0-9]+%/)) next
                bstr = substr(line, RSTART + 10, RLENGTH - 11)
                stat = "?"
                fc = substr(bstr, 1, 1)
                if (fc == "+" || fc == "-") {
                    stat = fc
                    batt = substr(bstr, 2) + 0
                } else {
                    batt = bstr + 0
                }
                if (batt < 0 || batt > 100) next

                time = $1 "T" $2
                name = extract_name(line)

                type = ""
                if (match(line, /, AcCa [^,]+/)) {
                    type = trim(substr(line, RSTART + 7, RLENGTH - 7))
                }
                if (type == "Headphone") type = "Headphones"

                vid = ""
                if (match(line, /[, ]VID 0[xX][0-9A-Fa-f]+/)) {
                    vstr = substr(line, RSTART, RLENGTH)
                    match(vstr, /0[xX][0-9A-Fa-f]+/)
                    vid = "0x" substr(vstr, RSTART + 2, RLENGTH - 2)
                }

                pid = ""
                if (match(line, /[, ]PID 0[xX][0-9A-Fa-f]+/)) {
                    pstr = substr(line, RSTART, RLENGTH)
                    match(pstr, /0[xX][0-9A-Fa-f]+/)
                    pid = "0x" substr(pstr, RSTART + 2, RLENGTH - 2)
                }

                vid_l = tolower(vid)
                pid_l = tolower(pid)
                name_l = tolower(name)

                mac = ""
                if (vid_l != "" && pid_l != "" && name_l != "" && ((vid_l ":" pid_l ":" name_l) in mac_by_vpn)) {
                    mac = mac_by_vpn[vid_l ":" pid_l ":" name_l]
                } else if (vid_l != "" && pid_l != "" && ((vid_l ":" pid_l) in mac_by_vp)) {
                    mac = mac_by_vp[vid_l ":" pid_l]
                } else if (name_l != "" && (name_l in mac_by_name)) {
                    mac = mac_by_name[name_l]
                }
                if (mac == "") next

                if ((type == "" || tolower(type) == "unknown") && (mac in type_by_mac)) {
                    type = type_by_mac[mac]
                }
                if (vid == "" && (mac in vid_by_mac)) vid = vid_by_mac[mac]
                if (pid == "" && (mac in pid_by_mac)) pid = pid_by_mac[mac]

                if (!(mac in seen)) {
                    seen[mac] = 1
                    order[++n_order] = mac
                }
                latest_time[mac] = time
                latest_vid[mac] = vid
                latest_pid[mac] = pid
                latest_type[mac] = type
                latest_mac[mac] = mac
                latest_name[mac] = name
                latest_batt[mac] = batt
                latest_stat[mac] = stat
            }

            END {
                if (!file2_started) flush_dev()
                for (i = 1; i <= n_order; i++) {
                    k = order[i]
                    printf "{\"time\": \"%s\", \"vid\": \"%s\", \"pid\": \"%s\", \"type\": \"%s\", \"mac\": \"%s\", \"name\": \"%s\", \"level\": %d, \"status\": \"%s\"}\n", \
                        json_escape(latest_time[k]), \
                        json_escape(latest_vid[k]), \
                        json_escape(latest_pid[k]), \
                        json_escape(latest_type[k]), \
                        json_escape(latest_mac[k]), \
                        json_escape(latest_name[k]), \
                        latest_batt[k], \
                        json_escape(latest_stat[k])
                }
            }
        ' <(printf '%s\n' "$btData") <(printf '%s\n' "$cbData")
    fi

    devData=`echo "$data"|grep -E "statedump: 0x001A Characteristic Value|statedump: 0x001D Characteristic Value"|grep -o "\[[A-z0-9 ]*\]"|sed 's/\[ //g;s/ \]//g'|awk '{if (NR%2==1) {line=$0} else {print line, $0}}'|awk 'length($0) == 23'`
    times=`echo "$data"|grep -E "statedump: 0x001D Characteristic Value"|awk '{print $1"T"$2}'`
    if [ -n "$devData" ] && [ `echo "$devData"|wc -l` = `echo "$times"|wc -l` ];then
        load_bt_data
        for i in `paste -d ' ' <(echo "$times") <(echo "$devData")`
        do
            if [ `echo $i|wc -w|tr -d " "` = "9" ];then
                time=`echo $i|awk '{print $1}'`
                batt=`echo $i|awk '{print "0x"$NF}'`
                vid=`echo $i|awk '{print "0x"$4$3}'`
                pid=`echo $i|awk '{print "0x"$6$5}'`
                name=`echo "$btData"|grep -B3 $pid|sed -n '1p'|sed 's/^ *//g;s/:$//g'`
                type=`echo "$btData"|grep -A5 $pid|grep "Minor Type: "|sed 's/^ *Minor Type: //g'`
                mac=`echo "$btData"|grep -B2 $pid|sed -n '1p'|sed 's/^ *Address: //g;s/:$//g'`
                echo "{\"time\": \"$time\", \"vid\": \"$vid\", \"pid\": \"$pid\", \"type\": \"$type\", \"mac\": \"$mac\", \"name\": \"$name\", \"level\": $(($batt)), \"status\": \"?\"}"
            fi
        done
    fi
else
    syslog=$1
    type=$2
    id=$3
    
    data=`$syslog $type -u $id --process SpringBoard -m '"Accessory Category" = Pencil;' -T SpringBoard`
    batt=`echo "$data"|grep "Current Capacity"|grep -o "[0-9]*"|sed -n '$p'`
    stat=`echo "$data"|grep "Is Charging"|grep -o "[0-9]*"|sed -n '$p'`
    model=`echo "$data"|grep "Product ID"|grep -o "[0-9]*"|sed -n '$p'`
    vendor=`echo "$data"|grep "Vendor ID"|grep -v Source|grep -o "[0-9]*"|sed -n '$p'`
    if [ x"$vendor" = "x76" ]; then vendor="Apple"; else vendor="Other"; fi
    
    #data=`$syslog $type -u $id -m 'name = Pencil' --process SpringBoard -T SpringBoard|tr ';' '\n'`
    #batt=`echo "$data"|grep "percentCharge ="|grep -o "[0-9]*"|sed -n '$p'`
    #stat=`echo "$data"|grep "charging ="|tr -d " "|sed 's/charging=//g'|sed -n '$p'`
    #model=`echo "$data"|grep "productIdentifier ="|grep -o "[0-9]*"|sed -n '$p'`
    #vendor=`echo "$data"|grep "vendor ="|tr -d " "|sed 's/vendor=//g'|sed -n '$p'`
    #if [ x"$stat" = "xYES" ]; then stat=1; else stat=0; fi
    echo "{\"level\": $batt, \"status\": $stat, \"model\": \"$model\", \"vendor\": \"$vendor\"}"
fi
