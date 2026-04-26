function vv() {
    # --- [1. 레이아웃 및 환경 설정] ---
    local PAGE_SIZE=8
    local UI_HEIGHT=$((PAGE_SIZE + 6))
    local MOVE_UP=$((UI_HEIGHT - 1))
    local PAD_SIZE=$((PAGE_SIZE - 1))

    local ORIGIN_PWD="$PWD"
    local PREV_PWD="$OLDPWD"
    local filter=""
    local filter_cursor=0    # filter 내 커서 위치
    local cursor_mode=0      # 0=일반, 1=커서이동 모드 (? 토글)
    local window_start=$PAD_SIZE
    local cursor_idx=$PAD_SIZE
    local sticky_anchor=0
    local cmd_mode=0         # 0=일반, 1=커맨드 입력 모드
    local cmd_input=""       # 커맨드 입력 버퍼
    local cmd_cursor=0       # cmd_input 내 커서 위치
    local cmd_hist_idx=-1    # 커맨드 히스토리 탐색 인덱스
    local bookmark_mode=0    # 0=일반, 1=북마크 목록 모드
    local flash_msg=""       # 1회성 상태 메시지
    local -a back_stack=()
    local -a forward_stack=()
    local -a cmd_history=()  # 세션 내 커맨드 히스토리
    local -a tab_candidates=() # 탭 완성 후보 목록 (표시용)
    local tab_cursor=0          # 탭 후보 커서

    local -a ALL_LINES=()
    local -a CLEAN_NAMES=()
    local -a MATCHED_IDX=()

    # 색상 변수
    local ESC_TIME=$'\e[1;32m'
    local ESC_PATH=$'\e[1;34m'
    local ESC_BROWN=$'\e[1;33m'
    local ESC_RESET=$'\e[0m'
    local ESC_HL_MATCH=$'\e[1;4;33m'
    local ESC_CURSOR=$'\e[1;36m'

    # --- [종료 처리] ---
    function _vv_clean_exit() {
        local FINAL="$PWD"
        tput cnorm; tput smam
        if [[ "$FINAL" == "$ORIGIN_PWD" ]]; then
            [[ -n "$PREV_PWD" ]] && { cd "$PREV_PWD" &>/dev/null; cd "$FINAL" &>/dev/null; }
        else
            cd "$ORIGIN_PWD" &>/dev/null; cd "$FINAL" &>/dev/null
        fi
        trap - SIGINT
        echo -ne "\n${ESC_TIME}[vv 종료]${ESC_RESET} ${ESC_PATH}${PWD}${ESC_RESET}\n"
    }

    trap '_vv_clean_exit; return' SIGINT

    # --- [북마크 로드] ---
    function _vv_load_bookmarks() {
        ALL_LINES=(); CLEAN_NAMES=()
        local bm_file="$HOME/.vv_bookmarks"
        [[ ! -f "$bm_file" ]] && return
        while IFS= read -r path; do
            [[ -z "$path" ]] && continue
            ALL_LINES+=("$path"); CLEAN_NAMES+=("$path")
        done < "$bm_file"
    }

    function _vv_bookmark_add() {
        local bm_file="$HOME/.vv_bookmarks"
        local cur="$(pwd -P)"
        if grep -qxF "$cur" "$bm_file" 2>/dev/null; then
            flash_msg="이미 등록된 북마크: ${cur}"
        else
            echo "$cur" >> "$bm_file"
            flash_msg="북마크 저장됨: ${cur}"
        fi
    }

    function _vv_bookmark_del() {
        local bm_file="$HOME/.vv_bookmarks"
        local target="$1"
        local tmp=$(grep -vxF "$target" "$bm_file" 2>/dev/null)
        echo "$tmp" > "$bm_file"
        flash_msg="북마크 삭제됨: ${target}"
    }

    # --- [데이터 로드] ---
    function _vv_load_data() {
        mapfile -t ALL_LINES < <(ls -alF --color=always | tail -n +2)
        CLEAN_NAMES=()
        for line in "${ALL_LINES[@]}"; do
            local name
            name=$(echo "$line" \
                | sed -r 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b\(B//g' \
                | sed -r 's/^([^ ]+ +){8}//' \
                | sed 's/ -> .*//' \
                | sed 's/[$*@%|=/]$//')
            CLEAN_NAMES+=("$name")
        done
    }

    # --- [페이지 프레임 계산] ---
    function _get_valid_frames() {
        local N=$1
        local L=$((N + 2 * PAD_SIZE))
        VALID_FRAMES=()
        local phase=$(( window_start % PAGE_SIZE ))
        for (( i=phase; i<L; i+=PAGE_SIZE )); do
            local has_file=0
            for (( j=0; j<PAGE_SIZE; j++ )); do
                local idx=$(( i + j ))
                [[ $idx -ge $PAD_SIZE && $idx -lt $((PAD_SIZE + N)) ]] && { has_file=1; break; }
            done
            [[ $has_file -eq 1 ]] && VALID_FRAMES+=($i)
        done
    }

    # --- [ANSI 인식 라인 자르기] ---
    function _vv_truncate_line() {
        local line="$1"
        local max_w="$2"
        local out="" w=0 i=0
        local len=${#line}
        while [[ $i -lt $len ]]; do
            local ch="${line:$i:1}"
            if [[ "$ch" == $'\e' ]]; then
                local seq="$ch"; i=$(( i + 1 ))
                if [[ $i -lt $len && "${line:$i:1}" == "[" ]]; then
                    seq+="["; i=$(( i + 1 ))
                    while [[ $i -lt $len ]]; do
                        local c="${line:$i:1}"
                        seq+="$c"; i=$(( i + 1 ))
                        [[ "$c" =~ [a-zA-Z] ]] && break
                    done
                elif [[ $i -lt $len ]]; then
                    seq+="${line:$i:1}"; i=$(( i + 1 ))
                fi
                out+="$seq"
            else
                if [[ $w -ge $max_w ]]; then out+=$'\e[0m~'; break; fi
                out+="$ch"; w=$(( w + 1 )); i=$(( i + 1 ))
            fi
        done
        _TRUNC_RESULT="$out"
    }

    # --- [단어 단위 이동 헬퍼 (범용)] ---
    function _word_left_in() {
        local buf="$1" pos=$2
        while [[ $pos -gt 0 && "${buf:$((pos-1)):1}" == " " ]]; do pos=$(( pos-1 )); done
        while [[ $pos -gt 0 && "${buf:$((pos-1)):1}" != " " ]]; do pos=$(( pos-1 )); done
        echo $pos
    }

    function _word_right_in() {
        local buf="$1" pos=$2 len=${#1}
        while [[ $pos -lt $len && "${buf:$pos:1}" == " " ]]; do pos=$(( pos+1 )); done
        while [[ $pos -lt $len && "${buf:$pos:1}" != " " ]]; do pos=$(( pos+1 )); done
        echo $pos
    }

    # --- [렌더링] ---
    function _vv_render() {
        local mode=$1
        local width=$(tput cols)
        local SEP=$(printf '%*s' "$width" | tr ' ' '=')
        local DASH=$(printf '%*s' "$width" | tr ' ' '-')
        local out=""

        MATCHED_IDX=()
        for i in "${!CLEAN_NAMES[@]}"; do
            [[ -z "$filter" || "${CLEAN_NAMES[$i]}" == *"$filter"* ]] && MATCHED_IDX+=($i)
        done
        local N=${#MATCHED_IDX[@]}

        if [[ "$mode" == "update" ]]; then
            out+="\033[${MOVE_UP}A"
        else
            for i in $(seq 1 $UI_HEIGHT); do echo ""; done
            out+="\033[${MOVE_UP}A"
        fi

        # 헤더
        out+="\r\033[K${ESC_BROWN}${SEP:0:$width}${ESC_RESET}\n"
        out+="\r\033[K${ESC_TIME}$(date +%H:%M:%S)${ESC_RESET} ${ESC_BROWN}[${ESC_RESET}$(id -un)($(id -gn))@${HOSTNAME} ${ESC_PATH}${PWD}${ESC_BROWN}]${ESC_RESET}\n"
        out+="\r\033[K${ESC_BROWN}${SEP:0:$width}${ESC_RESET}\n"

        # 파일 목록 or 탭 후보 목록
        if [[ ${#tab_candidates[@]} -gt 0 ]]; then
            for i in $(seq 0 $((PAGE_SIZE-1))); do
                out+="\r\033[K"
                if [[ $i -lt ${#tab_candidates[@]} ]]; then
                    local tc_mark="  "
                    [[ $i -eq $tab_cursor ]] && tc_mark="${ESC_CURSOR}> ${ESC_RESET}"
                    out+="${tc_mark}\e[1;33m${tab_candidates[$i]}\e[0m\n"
                else
                    out+="\n"
                fi
            done
        else
            for i in $(seq 0 $((PAGE_SIZE-1))); do
                local r_idx=$(( window_start + i ))
                out+="\r\033[K"
                local cursor_mark="  "
                [[ $r_idx -eq $cursor_idx ]] && cursor_mark="${ESC_CURSOR}> ${ESC_RESET}"

                if [[ $r_idx -ge $PAD_SIZE && $r_idx -lt $((PAD_SIZE + N)) ]]; then
                    local m_idx=${MATCHED_IDX[$((r_idx - PAD_SIZE))]}
                    local line="${ALL_LINES[$m_idx]}"
                    local name="${CLEAN_NAMES[$m_idx]}"
                    if [[ -n "$filter" ]]; then
                        local hl_name="${name//$filter/${ESC_HL_MATCH}${filter}${ESC_RESET}}"
                        line="${line/$name/$hl_name}"
                    fi
                    _vv_truncate_line "$line" $(( width - 2 ))
                    out+="${cursor_mark}${_TRUNC_RESULT}\n"
                else
                    out+="${cursor_mark}\n"
                fi
            done
        fi

        # 상태바
        local cur_n=0
        [[ $N -gt 0 ]] && cur_n=$(( cursor_idx - PAD_SIZE + 1 ))
        out+="\r\033[K${ESC_BROWN}${DASH:0:$width}${ESC_RESET}\n"
        local mode_ind=""
        [[ $bookmark_mode -eq 1 ]] && mode_ind="  \e[1;35m[BOOKMARKS]\e[0m"
        out+="\r\033[K\e[1;36m[${cur_n}/${N}]  B:${#back_stack[@]}  F:${#forward_stack[@]}\e[0m${mode_ind}\n"

        # 입력창
        local max_len=$(( width - 15 ))
        if [[ -n "$flash_msg" ]]; then
            out+="\r\033[K \e[1;32m>> ${flash_msg}\e[0m"
            flash_msg=""
        elif [[ $cmd_mode -eq 1 ]]; then
            local cc=$cmd_cursor ci="$cmd_input" disp_cmd
            if [[ ${#ci} -gt $max_len ]]; then
                local ws=$(( cc - max_len / 2 ))
                [[ $ws -lt 0 ]] && ws=0
                local we=$(( ws + max_len ))
                [[ $we -gt ${#ci} ]] && { we=${#ci}; ws=$(( we - max_len )); [[ $ws -lt 0 ]] && ws=0; }
                local cw=$(( cc - ws ))
                local cw_str="${ci:$ws:$max_len}"
                disp_cmd="…${cw_str:0:$cw}█${cw_str:$cw}…"
            else
                disp_cmd="${ci:0:$cc}█${ci:$cc}"
            fi
            out+="\r\033[K \e[1;31m:\e[0m ${disp_cmd}"
        elif [[ $cursor_mode -eq 1 ]]; then
            local f="$filter" fc=$filter_cursor disp_filter
            if [[ ${#f} -gt $max_len ]]; then
                local ws=$(( fc - max_len / 2 ))
                [[ $ws -lt 0 ]] && ws=0
                local we=$(( ws + max_len ))
                [[ $we -gt ${#f} ]] && { we=${#f}; ws=$(( we - max_len )); [[ $ws -lt 0 ]] && ws=0; }
                local fw=$(( fc - ws ))
                local fw_str="${f:$ws:$max_len}"
                disp_filter="…${fw_str:0:$fw}█${fw_str:$fw}…"
            else
                disp_filter="${f:0:$fc}█${f:$fc}"
            fi
            out+="\r\033[K \e[1;35m[EDIT]\e[0m >> Input: ${disp_filter}"
        else
            local disp_filter
            [[ ${#filter} -gt $max_len ]] \
                && disp_filter="...${filter: -$((max_len - 3))}" \
                || disp_filter="$filter"
            out+="\r\033[K >> Input: ${disp_filter}"
        fi

        echo -ne "$out"
    }

    # --- [히스토리 이동 헬퍼] ---
    function _vv_go_back() {
        [[ ${#back_stack[@]} -eq 0 ]] && return
        local last=$(( ${#back_stack[@]} - 1 ))
        local prev_path="${back_stack[$last]}"
        unset 'back_stack[$last]'; back_stack=("${back_stack[@]}")
        forward_stack+=("$(pwd -P)")
        cd "$prev_path" &>/dev/null
        filter=""; filter_cursor=0; cursor_mode=0
        cmd_mode=0; cmd_input=""; cmd_cursor=0; cmd_hist_idx=-1
        window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0
        tab_candidates=(); _vv_load_data
    }

    function _vv_go_forward() {
        [[ ${#forward_stack[@]} -eq 0 ]] && return
        local last=$(( ${#forward_stack[@]} - 1 ))
        local next_path="${forward_stack[$last]}"
        unset 'forward_stack[$last]'; forward_stack=("${forward_stack[@]}")
        back_stack+=("$(pwd -P)")
        cd "$next_path" &>/dev/null
        filter=""; filter_cursor=0; cursor_mode=0
        cmd_mode=0; cmd_input=""; cmd_cursor=0; cmd_hist_idx=-1
        window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0
        tab_candidates=(); _vv_load_data
    }

    # --- [초기화] ---
    _vv_load_data; tput civis; tput rmam; _vv_render "init"

    # --- [메인 루프] ---
    while true; do
        local N=${#MATCHED_IDX[@]}
        local L=$((N + 2 * PAD_SIZE))

        IFS= read -rsn1 key

        # 탭 후보 표시 중 → 탭 외 아무 키 누르면 닫기
        if [[ ${#tab_candidates[@]} -gt 0 && "$key" != $'\t' && "$key" != $'\e' ]]; then
            tab_candidates=(); tab_cursor=0
        fi

        case "$key" in

            # ── ESC 시퀀스 ──
            $'\e')
                read -rsn2 -t 0.2 next_keys
                if [[ "$next_keys" == "[1" ]]; then
                    read -rsn3 -t 0.2 more_keys
                    next_keys="[1${more_keys}"
                fi
                case "$next_keys" in

                    "[A") # ↑
                        if [[ ${#tab_candidates[@]} -gt 0 ]]; then
                            tab_cursor=$(( tab_cursor - 1 ))
                            [[ $tab_cursor -lt 0 ]] && tab_cursor=$(( ${#tab_candidates[@]} - 1 ))
                        else
                            local target=$(( cursor_idx - 1 ))
                            if [[ $target -ge $PAD_SIZE && $target -lt $((PAD_SIZE + N)) ]]; then
                                [[ $target -ge $window_start ]] \
                                    && cursor_idx=$target \
                                    || { cursor_idx=$target; window_start=$(( window_start - 1 )); }
                            elif [[ $window_start -gt 0 ]]; then
                                window_start=$(( window_start - 1 ))
                            fi
                            sticky_anchor=$(( cursor_idx - window_start ))
                        fi ;;

                    "[B") # ↓
                        if [[ ${#tab_candidates[@]} -gt 0 ]]; then
                            tab_cursor=$(( tab_cursor + 1 ))
                            [[ $tab_cursor -ge ${#tab_candidates[@]} ]] && tab_cursor=0
                        else
                            local target=$(( cursor_idx + 1 ))
                            if [[ $target -ge $PAD_SIZE && $target -lt $((PAD_SIZE + N)) ]]; then
                                [[ $target -lt $((window_start + PAGE_SIZE)) ]] \
                                    && cursor_idx=$target \
                                    || { cursor_idx=$target; window_start=$(( window_start + 1 )); }
                            elif [[ $((window_start + PAGE_SIZE)) -lt $L ]]; then
                                window_start=$(( window_start + 1 ))
                            fi
                            sticky_anchor=$(( cursor_idx - window_start ))
                        fi ;;

                    "[C") # →
                        if [[ $cmd_mode -eq 1 ]]; then
                            [[ $cmd_cursor -lt ${#cmd_input} ]] && cmd_cursor=$(( cmd_cursor + 1 ))
                        elif [[ $cursor_mode -eq 1 ]]; then
                            [[ $filter_cursor -lt ${#filter} ]] && filter_cursor=$(( filter_cursor + 1 ))
                        else
                            _get_valid_frames $N
                            local num_f=${#VALID_FRAMES[@]}
                            if [[ $num_f -gt 1 ]]; then
                                local cur_f_idx=0
                                for i in "${!VALID_FRAMES[@]}"; do
                                    [[ ${VALID_FRAMES[$i]} -eq $window_start ]] && cur_f_idx=$i
                                done
                                cur_f_idx=$(( (cur_f_idx + 1) % num_f ))
                                window_start=${VALID_FRAMES[$cur_f_idx]}
                                local temp_cursor=$(( window_start + sticky_anchor ))
                                if [[ $temp_cursor -lt $PAD_SIZE || $temp_cursor -ge $((PAD_SIZE + N)) ]]; then
                                    local min_d=999
                                    for (( i=0; i<PAGE_SIZE; i++ )); do
                                        local chk=$(( window_start + i ))
                                        if [[ $chk -ge $PAD_SIZE && $chk -lt $((PAD_SIZE + N)) ]]; then
                                            local dist=$(( i > sticky_anchor ? i - sticky_anchor : sticky_anchor - i ))
                                            [[ $dist -lt $min_d ]] && { min_d=$dist; temp_cursor=$chk; }
                                        fi
                                    done
                                fi
                                cursor_idx=$temp_cursor
                            fi
                        fi ;;

                    "[D") # ←
                        if [[ $cmd_mode -eq 1 ]]; then
                            [[ $cmd_cursor -gt 0 ]] && cmd_cursor=$(( cmd_cursor - 1 ))
                        elif [[ $cursor_mode -eq 1 ]]; then
                            [[ $filter_cursor -gt 0 ]] && filter_cursor=$(( filter_cursor - 1 ))
                        else
                            _get_valid_frames $N
                            local num_f=${#VALID_FRAMES[@]}
                            if [[ $num_f -gt 1 ]]; then
                                local cur_f_idx=0
                                for i in "${!VALID_FRAMES[@]}"; do
                                    [[ ${VALID_FRAMES[$i]} -eq $window_start ]] && cur_f_idx=$i
                                done
                                cur_f_idx=$(( (cur_f_idx - 1 + num_f) % num_f ))
                                window_start=${VALID_FRAMES[$cur_f_idx]}
                                local temp_cursor=$(( window_start + sticky_anchor ))
                                if [[ $temp_cursor -lt $PAD_SIZE || $temp_cursor -ge $((PAD_SIZE + N)) ]]; then
                                    local min_d=999
                                    for (( i=0; i<PAGE_SIZE; i++ )); do
                                        local chk=$(( window_start + i ))
                                        if [[ $chk -ge $PAD_SIZE && $chk -lt $((PAD_SIZE + N)) ]]; then
                                            local dist=$(( i > sticky_anchor ? i - sticky_anchor : sticky_anchor - i ))
                                            [[ $dist -lt $min_d ]] && { min_d=$dist; temp_cursor=$chk; }
                                        fi
                                    done
                                fi
                                cursor_idx=$temp_cursor
                            fi
                        fi ;;

                    "[1;5C") _vv_go_forward ;;  # Ctrl+→
                    "[1;5D") _vv_go_back ;;     # Ctrl+←

                    "") # 단독 ESC
                        if [[ $cmd_mode -eq 1 ]]; then
                            cmd_mode=0; cmd_input=""; cmd_cursor=0; cmd_hist_idx=-1
                        elif [[ $cursor_mode -eq 1 ]]; then
                            cursor_mode=0; filter_cursor=${#filter}
                        fi ;;
                esac ;;

            # ── 탭 완성 ──
            $'\t')
                if [[ $cmd_mode -eq 1 ]]; then
                    local cmd_prefix="${cmd_input% *}"
                    local cmd_last="${cmd_input##* }"
                    [[ "$cmd_input" != *" "* ]] && cmd_prefix="" && cmd_last="$cmd_input"
                    local -a candidates=()
                    mapfile -t candidates < <(compgen -f "$cmd_last" 2>/dev/null)
                    if [[ ${#candidates[@]} -eq 1 ]]; then
                        local completed="${candidates[0]}"
                        [[ -d "$completed" ]] && completed+="/"
                        [[ -z "$cmd_prefix" ]] && cmd_input="$completed" || cmd_input="${cmd_prefix} ${completed}"
                        cmd_cursor=${#cmd_input}; tab_candidates=()
                    elif [[ ${#candidates[@]} -gt 1 ]]; then
                        local first="${candidates[0]}"; local common=""
                        for ((i=0; i<${#first}; i++)); do
                            local char="${first:i:1}"; local ok=1
                            for c in "${candidates[@]}"; do [[ "${c:i:1}" != "$char" ]] && ok=0 && break; done
                            [[ $ok -eq 1 ]] && common+="$char" || break
                        done
                        [[ -z "$cmd_prefix" ]] && cmd_input="$common" || cmd_input="${cmd_prefix} ${common}"
                        cmd_cursor=${#cmd_input}
                        tab_candidates=("${candidates[@]}")
                    fi
                elif [[ $N -eq 1 ]]; then
                    filter="${CLEAN_NAMES[${MATCHED_IDX[0]}]}"; filter_cursor=${#filter}
                elif [[ $N -gt 1 && -n "$filter" ]]; then
                    local -a subs=()
                    for idx in "${MATCHED_IDX[@]}"; do
                        subs+=("$filter${CLEAN_NAMES[$idx]#*"$filter"}")
                    done
                    local first="${subs[0]}"; local common=""
                    for ((i=0; i<${#first}; i++)); do
                        local char="${first:i:1}"
                        for s in "${subs[@]}"; do [[ "${s:i:1}" != "$char" ]] && break 2; done
                        common+="$char"
                    done
                    filter="$common"; filter_cursor=${#filter}
                fi ;;

            # ── 백스페이스 ──
            $'\177'|$'\010')
                if [[ $cmd_mode -eq 1 ]]; then
                    if [[ $cmd_cursor -gt 0 ]]; then
                        cmd_input="${cmd_input:0:$((cmd_cursor-1))}${cmd_input:$cmd_cursor}"
                        cmd_cursor=$(( cmd_cursor - 1 ))
                    else
                        cmd_mode=0; cmd_hist_idx=-1
                    fi
                elif [[ $cursor_mode -eq 1 && $filter_cursor -gt 0 ]]; then
                    filter="${filter:0:$((filter_cursor-1))}${filter:$filter_cursor}"
                    filter_cursor=$(( filter_cursor - 1 ))
                    window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0
                elif [[ $cursor_mode -eq 0 && -n "$filter" ]]; then
                    filter="${filter%?}"; filter_cursor=${#filter}
                    window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0
                fi ;;

            # ── readline 단축키 (filter & cmd_input 공용) ──
            $'\002') # Ctrl+B : 단어 단위 왼쪽
                if [[ $cmd_mode -eq 1 ]]; then
                    cmd_cursor=$(_word_left_in "$cmd_input" $cmd_cursor)
                else
                    filter_cursor=$(_word_left_in "$filter" $filter_cursor)
                fi ;;

            $'\006') # Ctrl+F : 단어 단위 오른쪽
                if [[ $cmd_mode -eq 1 ]]; then
                    cmd_cursor=$(_word_right_in "$cmd_input" $cmd_cursor)
                else
                    filter_cursor=$(_word_right_in "$filter" $filter_cursor)
                fi ;;

            $'\001') # Ctrl+A : 맨 앞
                [[ $cmd_mode -eq 1 ]] && cmd_cursor=0 || filter_cursor=0 ;;

            $'\005') # Ctrl+E : 맨 뒤
                [[ $cmd_mode -eq 1 ]] && cmd_cursor=${#cmd_input} || filter_cursor=${#filter} ;;

            $'\027') # Ctrl+W : 단어 단위 뒤로 삭제
                if [[ $cmd_mode -eq 1 ]]; then
                    local old_pos=$cmd_cursor
                    cmd_cursor=$(_word_left_in "$cmd_input" $cmd_cursor)
                    cmd_input="${cmd_input:0:$cmd_cursor}${cmd_input:$old_pos}"
                elif [[ $filter_cursor -gt 0 ]]; then
                    local old_pos=$filter_cursor
                    filter_cursor=$(_word_left_in "$filter" $filter_cursor)
                    filter="${filter:0:$filter_cursor}${filter:$old_pos}"
                    window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0
                fi ;;

            $'\025') # Ctrl+U : 커서 앞 전부 삭제
                if [[ $cmd_mode -eq 1 ]]; then
                    cmd_input="${cmd_input:$cmd_cursor}"; cmd_cursor=0
                else
                    filter="${filter:$filter_cursor}"; filter_cursor=0
                    window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0
                fi ;;

            $'\013') # Ctrl+K : 커서 뒤 전부 삭제
                if [[ $cmd_mode -eq 1 ]]; then
                    cmd_input="${cmd_input:0:$cmd_cursor}"
                else
                    filter="${filter:0:$filter_cursor}"
                    window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0
                fi ;;

            # ── Ctrl+Space : 현재 선택 파일명을 cmd_input 에 삽입 ──
            $'\000')
                if [[ $cmd_mode -eq 1 ]]; then
                    local f_idx=$(( cursor_idx - PAD_SIZE ))
                    if [[ $f_idx -ge 0 && $f_idx -lt $N ]]; then
                        local fname="${CLEAN_NAMES[${MATCHED_IDX[$f_idx]}]}"
                        cmd_input="${cmd_input:0:$cmd_cursor}${fname}${cmd_input:$cmd_cursor}"
                        cmd_cursor=$(( cmd_cursor + ${#fname} ))
                    fi
                fi ;;

            # ── Enter ──
            "")
                # 탭 후보 표시 중 → Enter 로 선택
                if [[ ${#tab_candidates[@]} -gt 0 ]]; then
                    local selected="${tab_candidates[$tab_cursor]}"
                    local cmd_prefix="${cmd_input% *}"
                    [[ "$cmd_input" != *" "* ]] && cmd_prefix=""
                    [[ -d "$selected" ]] && selected+="/"
                    [[ -z "$cmd_prefix" ]] && cmd_input="$selected" || cmd_input="${cmd_prefix} ${selected}"
                    cmd_cursor=${#cmd_input}
                    tab_candidates=(); tab_cursor=0
                elif [[ $cmd_mode -eq 1 ]]; then
                    local cmd="$cmd_input"
                    cmd_mode=0; cmd_input=""; cmd_cursor=0; cmd_hist_idx=-1
                    if [[ -n "$cmd" ]]; then
                        cmd_history+=("$cmd")
                        history -s "$cmd"
                        tput cnorm; tput smam; echo ""
                        if [[ "$cmd" =~ ^cd[[:space:]] || "$cmd" == "cd" ]]; then
                            back_stack+=("$(pwd -P)"); forward_stack=()
                        fi
                        eval "$cmd"
                        echo ""
                        echo -ne "${ESC_BROWN}---[Enter 키를 누르면 vv로 돌아갑니다]---${ESC_RESET}"
                        read -rsn1
                        tput civis; tput rmam
                        if [[ "$cmd" =~ ^cd ]]; then
                            filter=""; filter_cursor=0; cursor_mode=0
                            window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0
                        fi
                        tab_candidates=(); _vv_load_data; _vv_render "init"; continue
                    fi
                fi
                local f_idx=$(( cursor_idx - PAD_SIZE ))
                if [[ $f_idx -ge 0 && $f_idx -lt $N ]]; then
                    local target="${CLEAN_NAMES[${MATCHED_IDX[$f_idx]}]}"
                    if [[ $bookmark_mode -eq 1 ]]; then
                        if [[ -d "$target" ]]; then
                            bookmark_mode=0
                            back_stack+=("$(pwd -P)"); forward_stack=()
                            cd "$target" &>/dev/null
                            filter=""; filter_cursor=0; cursor_mode=0
                            window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0
                            _vv_load_data
                        else
                            flash_msg="경로 없음: ${target}"
                        fi
                    elif [[ -d "$target" || -L "$target" ]]; then
                        back_stack+=("$(pwd -P)"); forward_stack=()
                        cd -P "$target"
                        filter=""; filter_cursor=0; cursor_mode=0
                        window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0
                        _vv_load_data
                    elif [[ -e "$target" ]]; then
                        tput cnorm; tput smam
                        vim "$target"
                        tput civis; tput rmam
                        _vv_load_data
                    fi
                fi ;;

            # ── Ctrl+R : 새로고침 ──
            $'\022')
                [[ $bookmark_mode -eq 1 ]] && _vv_load_bookmarks || _vv_load_data ;;

            # ── Ctrl+D : 북마크 추가/삭제 ──
            $'\004')
                if [[ $bookmark_mode -eq 1 ]]; then
                    local f_idx=$(( cursor_idx - PAD_SIZE ))
                    if [[ $f_idx -ge 0 && $f_idx -lt $N ]]; then
                        _vv_bookmark_del "${CLEAN_NAMES[${MATCHED_IDX[$f_idx]}]}"
                        _vv_load_bookmarks
                        window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0
                    fi
                else
                    _vv_bookmark_add
                fi ;;

            # ── Ctrl+G : 북마크 모드 토글 ──
            $'\007')
                if [[ $bookmark_mode -eq 0 ]]; then
                    bookmark_mode=1; _vv_load_bookmarks
                else
                    bookmark_mode=0; _vv_load_data
                fi
                filter=""; filter_cursor=0; cursor_mode=0
                window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0 ;;

            # ── ? : 커서모드 토글 ──
            "?")
                if [[ $cmd_mode -eq 0 ]]; then
                    cursor_mode=$(( 1 - cursor_mode ))
                    filter_cursor=${#filter}
                fi ;;

            # ── : : 커맨드 모드 진입 ──
            ":")
                if [[ $cmd_mode -eq 0 && $cursor_mode -eq 0 ]]; then
                    cmd_mode=1; cmd_input=""; cmd_cursor=0; cmd_hist_idx=-1
                elif [[ $cmd_mode -eq 1 ]]; then
                    cmd_input="${cmd_input:0:$cmd_cursor}:${cmd_input:$cmd_cursor}"
                    cmd_cursor=$(( cmd_cursor + 1 ))
                else
                    filter="${filter:0:$filter_cursor}:${filter:$filter_cursor}"
                    filter_cursor=$(( filter_cursor + 1 ))
                    window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0
                fi ;;

            # ── 일반 문자 입력 ──
            *)
                if [[ $cmd_mode -eq 1 ]]; then
                    cmd_input="${cmd_input:0:$cmd_cursor}${key}${cmd_input:$cmd_cursor}"
                    cmd_cursor=$(( cmd_cursor + 1 ))
                elif [[ $cursor_mode -eq 1 ]]; then
                    filter="${filter:0:$filter_cursor}${key}${filter:$filter_cursor}"
                    filter_cursor=$(( filter_cursor + 1 ))
                    window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0
                else
                    filter+="$key"; filter_cursor=${#filter}
                    window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0
                fi ;;

        esac
        _vv_render "update"
    done
}