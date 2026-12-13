# Source after the prompt theme in an interactive zsh.
[[ -o interactive && -z ${__harf_loaded-} ]] || return 0
typeset -g __harf_loaded=1 __harf_running=0

__harf_directory() {
    emulate -L zsh
    local LC_ALL=C encoded='' byte escaped
    local -i i
    for ((i=1; i<=${#PWD}; i++)); do
        byte=${PWD[i]}
        case $byte in
            [a-zA-Z0-9/._~-]) encoded+=$byte ;;
            *) printf -v escaped '%%%02X' "'$byte"; encoded+=$escaped ;;
        esac
    done
    printf '\033]7;file://%s\007' "$encoded"
}

__harf_preexec() {
    __harf_running=1
    local line=$1
    if [[ ${HARF_COMMAND_HISTORY-} != 0 && -n $line && ${#line} -le 2048 &&
          $line != [[:space:]]* && $line != *[[:cntrl:]]* ]]; then
        line=${line//\%/%25}
        printf '\033]133;C;cmdline_url=%s\007' "${line//;/%3B}"
    else
        printf '\033]133;C\007'
    fi
}

__harf_precmd() {
    local result=$?
    if (( __harf_running )); then
        printf '\033]133;D;%d\007' "$result"
        __harf_running=0
    fi
    if [[ ${__harf_pwd-} != "$PWD" ]]; then
        __harf_directory
        typeset -g __harf_pwd=$PWD
    fi
    local end=$'%{\033]133;B\007%}'
    [[ $PS1 == *"$end" ]] || PS1+=$end
    printf '\033]133;A\007'
}

autoload -Uz add-zsh-hook
add-zsh-hook preexec __harf_preexec
add-zsh-hook precmd __harf_precmd
