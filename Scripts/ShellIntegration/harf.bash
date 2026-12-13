# Source after the prompt theme in interactive Bash (including macOS Bash 3.2).
[[ $- == *i* && -z ${__harf_loaded-} ]] || return 0
# Never displace a debugger or another preexec integration.
if [[ -n $(trap -p DEBUG) ]]; then
    printf '%s\n' 'Harf: existing DEBUG trap, skipping integration.' >&2
    return 1
fi
__harf_loaded=1
__harf_state=prompt

__harf_directory() {
    local LC_ALL=C path='' byte escaped i
    for ((i=0; i<${#PWD}; i++)); do
        byte=${PWD:i:1}
        case $byte in
            [a-zA-Z0-9/._~-]) path+=$byte ;;
            *) printf -v escaped '%%%02X' "'$byte"; path+="%${escaped: -2}" ;;
        esac
    done
    printf '\033]7;file://%s\007' "$path"
}

__harf_prompt() {
    local result=$?
    if [[ $__harf_state == running ]]; then
        printf '\033]133;D;%d\007' "$result"
    fi
    __harf_state=prompt
    # Pass the command status through to existing PROMPT_COMMAND hooks.
    return "$result"
}

__harf_ready() {
    if [[ ${__harf_pwd-} != "$PWD" ]]; then
        __harf_directory
        __harf_pwd=$PWD
    fi
    local end='\[\033]133;B\007\]'
    [[ $PS1 == *"$end" ]] || PS1+=$end
    printf '\033]133;A\007'
    __harf_state=ready
}

if [[ $(declare -p PROMPT_COMMAND 2>/dev/null) == 'declare -a '* ]]; then
    PROMPT_COMMAND=(__harf_prompt "${PROMPT_COMMAND[@]}" __harf_ready)
else
    PROMPT_COMMAND=$'__harf_prompt\n'"${PROMPT_COMMAND-}"$'\n__harf_ready'
fi
# Seed the history number so an ignored command cannot replay the last entry.
if [[ ${HARF_COMMAND_HISTORY-} != 0 && -o history ]]; then
    __harf_last_number=$(HISTTIMEFORMAT='__harf_line__' builtin history 1)
    __harf_last_number=${__harf_last_number%%__harf_line__*}
fi

__harf_begin() {
    __harf_state=running
    local line='' HISTTIMEFORMAT='__harf_line__'
    if [[ ${HARF_COMMAND_HISTORY-} != 0 && -o history ]]; then
        line=$(builtin history 1)
        local number=${line%%__harf_line__*}
        if [[ $line == *__harf_line__* && $number != "${__harf_last_number-}" ]]; then
            line=${line#*__harf_line__}
        else
            line=''
        fi
        __harf_last_number=$number
    fi
    if [[ -n $line && ${#line} -le 2048 && $line != [[:space:]]* && $line != *[[:cntrl:]]* ]]; then
        line=${line//\%/%25}
        printf '\033]133;C;cmdline_url=%s\007' "${line//;/%3B}"
    else
        printf '\033]133;C\007'
    fi
}
trap 'if [[ $__harf_state == ready && $BASH_COMMAND != __harf_prompt ]]; then __harf_begin; fi' DEBUG
