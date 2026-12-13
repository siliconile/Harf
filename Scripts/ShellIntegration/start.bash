# Run once at the first prompt, after Bash has read the normal login profile.
PROMPT_COMMAND=${PROMPT_COMMAND/'__harf_debug=$(trap -p DEBUG); builtin source "$HARF_BASH_START"'}
PROMPT_COMMAND=${PROMPT_COMMAND%$'\n'}
export -n PROMPT_COMMAND
unset HARF_BASH_START
# Bash 3.2 hides the caller's DEBUG trap inside sourced files.
if [[ -n ${__harf_debug-} ]]; then unset __harf_debug; return 0; fi
unset __harf_debug
builtin source "${BASH_SOURCE[0]%/*}/harf.bash" || :
if [[ ${__harf_loaded-} == 1 ]]; then
    __harf_prompt
    __harf_ready
fi
