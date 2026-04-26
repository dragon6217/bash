function vv() {
    # --- [1. 가변 레이아웃 설정] ---
    local PAGE_SIZE=4        # 유저님이 예시로 든 n=4 (원하는 대로 변경 가능)
    local UI_HEIGHT=$((PAGE_SIZE + 6))
    local MOVE_UP=$((UI_HEIGHT - 1))
    local PAD_SIZE=$((PAGE_SIZE - 1))
    
    local filter=""
    local window_start=$PAD_SIZE   # 리본 상의 프레임 시작 인덱스
    local cursor_idx=$PAD_SIZE     # 리본 상의 커서(>) 인덱스
    local sticky_anchor=0          # 좌우 이동 시 기억할 상대 줄 번호
    
    local -a ALL_LINES=()
    local -a CLEAN_NAMES=()
    local -a MATCHED_IDX=()

    local ESC_RESET="\e[0m"
    local ESC_BROWN="\e[38;5;137m"
    local ESC_TIME="\e[38;5;145m"
    local ESC_HIGHLIGHT="\e[1;33m"

    function _vv_load_data() {
        mapfile -t ALL_LINES < <(ls -alF --color=always | tail -n +2)
        CLEAN_NAMES=()
        for line in "${ALL_LINES[@]}"; do
            local name=$(echo "$line" | sed -r 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b\(B//g' | sed -r 's/^([^ ]+ +){8}//' | sed 's/ -> .*//' | sed 's/[$*@%|=/]$//')
            CLEAN_NAMES+=("$name")
        done
    }

    # --- [G3 핵심: 프레임 생성 로직] ---
    function _get_valid_frames() {
        local N=$1
        local L=$((N + 2 * PAD_SIZE))
        local offset=$(( window_start % PAGE_SIZE ))
        VALID_FRAMES=()
        for (( i=offset; i<L; i+=PAGE_SIZE )); do
            local has_file=0
            for (( j=0; j<PAGE_SIZE; j++ )); do
                local idx=$(( i + j ))
                if [[ $idx -ge $PAD_SIZE && $idx -lt $((PAD_SIZE + N)) ]]; then
                    has_file=1; break
                fi
            done
            [[ $has_file -eq 1 ]] && VALID_FRAMES+=($i)
        done
    }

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
        local L=$((N + 2 * PAD_SIZE))

        if [[ "$mode" == "update" ]]; then out+="\033[${MOVE_UP}A"; else
            for i in $(seq 1 $UI_HEIGHT); do echo ""; done; out+="\033[${MOVE_UP}A"; fi

        out+="\r\033[K${ESC_BROWN}${SEP:0:$width}${ESC_RESET}\n"
        out+="\r\033[K${ESC_TIME}$(date +%H:%M:%S)${ESC_RESET} ${ESC_BROWN}[${ESC_RESET}${PWD:0:$((width-20))}${ESC_BROWN}]\e[0m\n"
        out+="\r\033[K${ESC_BROWN}${SEP:0:$width}${ESC_RESET}\n"

        for i in $(seq 0 $((PAGE_SIZE-1))); do
            local r_idx=$(( window_start + i ))
            out+="\r\033[K"
            local cursor="  "
            [[ $r_idx -eq $cursor_idx ]] && cursor="${ESC_HIGHLIGHT}> ${ESC_RESET}"

            if [[ $r_idx -ge $PAD_SIZE && $r_idx -lt $((PAD_SIZE + N)) ]]; then
                local f_idx=$(( r_idx - PAD_SIZE ))
                out+="${cursor}${ALL_LINES[${MATCHED_IDX[$f_idx]}]::width-2}\n"
            else
                out+="${cursor}\n" # 공백 표시
            fi
        done

        local current_f_num=$(( cursor_idx - PAD_SIZE + 1 ))
        out+="\r\033[K${ESC_BROWN}${DASH:0:$width}${ESC_RESET}\n"
        out+="\r\033[K\e[1;36m[${current_f_num}/${N}] (Window: $window_start)\e[0m\n"
        out+="\r\033[K >> Input: ${filter:0:$((width-12))}"
        echo -ne "$out"
    }

    _vv_load_data; tput civis; _vv_render "init"

    while true; do
        local N=${#MATCHED_IDX[@]}
        local L=$((N + 2 * PAD_SIZE))

        IFS= read -rsn1 key
        case "$key" in
            $'\e') read -rsn2 -t 0.05 next_keys
                case "$next_keys" in
                    "[A") # --- 위 (Up) ---
                        local target=$(( cursor_idx - 1 ))
                        if [[ $target -ge $PAD_SIZE && $target -lt $((PAD_SIZE + N)) ]]; then
                            cursor_idx=$target
                        elif [[ $window_start -gt 0 ]]; then
                            window_start=$(( window_start - 1 ))
                        fi ;;
                    "[B") # --- 아래 (Down) ---
                        local target=$(( cursor_idx + 1 ))
                        if [[ $target -ge $PAD_SIZE && $target -lt $((PAD_SIZE + N)) ]]; then
                            cursor_idx=$target
                        elif [[ $((window_start + PAGE_SIZE)) -lt $L ]]; then
                            window_start=$(( window_start + 1 ))
                        fi ;;
                    "[C"|"[D") # --- 오/왼 (Warp) ---
                        _get_valid_frames $N
                        local num_frames=${#VALID_FRAMES[@]}
                        if [[ $num_frames -gt 1 ]]; then
                            local current_f_idx=0
                            for i in "${!VALID_FRAMES[@]}"; do
                                [[ ${VALID_FRAMES[$i]} -eq $window_start ]] && current_f_idx=$i
                            done
                            
                            if [[ "$next_keys" == "[C" ]]; then
                                current_f_idx=$(( (current_f_idx + 1) % num_frames ))
                            else
                                current_f_idx=$(( (current_f_idx - 1 + num_frames) % num_frames ))
                            fi
                            
                            window_start=${VALID_FRAMES[$current_f_idx]}
                            # 스티키 앵커 적용
                            cursor_idx=$(( window_start + sticky_anchor ))
                            # 자석 보정: 빈칸이면 가장 가까운 파일로
                            if [[ $cursor_idx -lt $PAD_SIZE || $cursor_idx -ge $((PAD_SIZE + N)) ]]; then
                                local min_dist=999
                                for (( i=0; i<PAGE_SIZE; i++ )); do
                                    local check=$(( window_start + i ))
                                    if [[ $check -ge $PAD_SIZE && $check -lt $((PAD_SIZE + N)) ]]; then
                                        local dist=$(( i > sticky_anchor ? i - sticky_anchor : sticky_anchor - i ))
                                        if [[ $dist -lt $min_dist ]]; then
                                            min_dist=$dist; cursor_idx=$check
                                        fi
                                    fi
                                done
                            fi
                        fi ;;
                esac
                sticky_anchor=$(( cursor_idx - window_start )) ;;
            $'\t') 
                local f_idx=$(( cursor_idx - PAD_SIZE ))
                [[ $f_idx -ge 0 && $f_idx -lt $N ]] && filter="${CLEAN_NAMES[${MATCHED_IDX[$f_idx]}]}" ;;
            $'\177'|$'\010') filter="${filter%?}"; window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0 ;;
            "") # 엔터
                local f_idx=$(( cursor_idx - PAD_SIZE ))
                if [[ $f_idx -ge 0 && $f_idx -lt $N ]]; then
                    local target="${CLEAN_NAMES[${MATCHED_IDX[$f_idx]}]}"
                    if [[ -d "$target" || -L "$target" ]]; then
                        cd -P "$target"; filter=""; window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0; _vv_load_data
                    elif [[ -e "$target" ]]; then
                        tput cnorm; vim "$target"; tput civis; _vv_load_data
                    fi
                fi ;;
            $'\022') _vv_load_data ;;
            q) break ;;
            *) filter+="$key"; window_start=$PAD_SIZE; cursor_idx=$PAD_SIZE; sticky_anchor=0 ;;
        esac
        _vv_render "update"
    done
    echo -ne "\033[${MOVE_UP}A"; tput ed; tput cnorm; echo -e "${ESC_TIME}[vv 종료]${ESC_RESET} ${PWD}"
}