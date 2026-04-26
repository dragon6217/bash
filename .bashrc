# export PS1="\n\[\e[1;32m\]\t \[\e[m\][\u@\h \[\e[1;34m\]\w\[\e[m\]]\n\$ "
export PS1="\n\[\e[1;32m\]\t \[\e[1;33m\][\[\e[m\]\u@\h \[\e[1;34m\]\$PWD\[\e[1;33m\]]\n\$ \[\e[m\]"

# 1. 대소문자 무시 (desk만 쳐도 Desktop 완성)

bind "set completion-ignore-case on"



# 2. 탭 한 번만 눌러도 바로 목록 보여주기 (원래는 두 번 눌러야 함)

bind "set show-all-if-ambiguous on"



# 3. 경로 자동완성 시 폴더면 끝에 / 자동으로 붙이기

bind "set mark-directories on"



# 입력 중인 글자로 시작하는 히스토리만 검색 (방향키 위/아래)

bind '"\e[A": history-search-backward'

bind '"\e[B": history-search-forward'



# --- [1] 색상 전역 변수 (PS1과 공유) ---
ESC_TIME=$'\e[1;32m'
ESC_PATH=$'\e[1;34m'
ESC_BROWN=$'\e[1;33m'
ESC_RESET=$'\e[0m'

# --- [2] vv 함수 시작 ---
function vv() {
    local START_DIR="$PWD"
    local ORIGIN_PWD="$PWD"
    local PREV_PWD="$OLDPWD" # vv 실행 전의 '이전 경로'를 미리 저장
    local filter=""
    local page_start=1
    local page_size=10
    local -a ALL_LINES

    # [지능형 경로 세탁 함수]
    function _vv_clean_exit() {
        local FINAL="$PWD"
        if [[ "$FINAL" == "$ORIGIN_PWD" ]]; then
            # 1. 제자리에서 끝났을 때: vv 시작 전의 '진짜 이전 경로'를 OLDPWD로 복구
            if [[ -n "$PREV_PWD" ]]; then
                cd "$PREV_PWD" > /dev/null 2>&1
                cd "$FINAL" > /dev/null 2>&1
            fi
        else
            # 2. 다른 폴더로 이동해서 끝났을 때: vv 시작 지점을 OLDPWD로 설정
            cd "$ORIGIN_PWD" > /dev/null 2>&1
            cd "$FINAL" > /dev/null 2>&1
        fi
        trap - INT
    }

    trap '_vv_clean_exit; return' INT

    while true; do
        if [[ ${#ALL_LINES[@]} -eq 0 ]]; then
            mapfile -t ALL_LINES < <(ls -alF --color=always | tail -n +2)
        fi

        local width=$(tput cols)
        local SEP=$(printf '=%.0s' $(seq 1 $width))
        
        # [수정] 무조건 절대 경로($PWD)로 출력
        echo -e "\n\n${ESC_BROWN}${SEP}${ESC_RESET}"
        echo -e "${ESC_TIME}$(date +%H:%M:%S)${ESC_RESET} ${ESC_BROWN}[${ESC_RESET}${USER}@${HOSTNAME} ${ESC_PATH}${PWD}${ESC_BROWN}]${ESC_RESET}"
        echo -e "${ESC_BROWN}${SEP}${ESC_RESET}"

        local -a MATCHED_IDX=()
        local fuzzy_pat="*${filter//?/*&}*"
        for i in "${!ALL_LINES[@]}"; do
            local line="${ALL_LINES[$i]}"
            local clean_name="${line##* }"
            clean_name="${clean_name//[$*@%|=]/}"
            if [[ "${clean_name,,}" == ${fuzzy_pat,,} ]]; then
                MATCHED_IDX+=($i)
            fi
        done

        local total=${#MATCHED_IDX[@]}
        local page_end=$((page_start + page_size - 1))
        [[ $page_end -gt $total ]] && page_end=$total

        for ((i=page_start; i<=page_end; i++)); do
            local idx=${MATCHED_IDX[$i-1]}
            printf "%3d) %s\n" $((idx + 1)) "${ALL_LINES[$idx]}"
        done

        local disp_count=$((page_end - page_start + 1))
        [[ $total -eq 0 ]] && disp_count=0
        for ((j=disp_count; j<page_size; j++)); do echo ""; done

        echo -e "${ESC_BROWN}${SEP}${ESC_RESET}"
        echo -en "\e[1;36m[Page: $((total > 0 ? page_start : 0))~$page_end / $total] "
        [[ -n "$filter" ]] && echo -n "(Filter: $filter) "
        echo -e "\e[0m"
        
        read -p "📂 [번호]:이동 []:페이지 [/]:검색 [u]:상위 [q]:종료 # " input

        case "$input" in
            q) _vv_clean_exit; break ;;
            "\]") 
                if [[ $page_end -lt $total ]]; then page_start=$((page_start + page_size))
                else page_start=1; fi ;;
            "\[") 
                if [[ $page_start -gt 1 ]]; then page_start=$((page_start - page_size))
                else page_start=$(((total-1)/page_size*page_size + 1)); fi ;;
            u) cd ..; filter=""; page_start=1; ALL_LINES=();;
            -) cd "$START_DIR"; filter=""; page_start=1; ALL_LINES=();;
            /*) filter="${input:1}"; page_start=1 ;;
            [0-9]*)
                local sel_line="${ALL_LINES[$((input-1))]}"
                if [[ -n "$sel_line" ]]; then
                    local target=$(echo "$sel_line" | sed 's/\x1b\[[0-9;]*m//g' | awk '{print $NF}' | sed 's/[$*@%|=]$//')
                    if [[ -d "$target" ]]; then 
                        cd "$target"; filter=""; page_start=1; ALL_LINES=();
                    elif [[ -e "$target" ]]; then 
                        vim "$target"; 
                    fi
                fi ;;
            "") continue ;;
            *) echo -e "\e[1;31m⚠ 잘못된 입력\e[0m"; sleep 0.5 ;;
        esac
    done
}