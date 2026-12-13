# Restore the real dotfile directory before zsh reads any user startup files.
typeset -g __harf_script=${ZDOTDIR:h}/harf.zsh
if [[ -v HARF_ORIGINAL_ZDOTDIR ]]; then
    export ZDOTDIR=$HARF_ORIGINAL_ZDOTDIR
    unset HARF_ORIGINAL_ZDOTDIR
else
    unset ZDOTDIR
fi
if [[ -r ${ZDOTDIR-$HOME}/.zshenv && ! ${ZDOTDIR-$HOME}/.zshenv -ef ${__harf_script:h}/zsh/.zshenv ]]; then
    builtin source "${ZDOTDIR-$HOME}/.zshenv"
fi

# Install after .zshrc and .zlogin have configured the prompt.
__harf_init() {
    precmd_functions=(${precmd_functions:#__harf_init})
    unfunction __harf_init
    if [[ -z ${__harf_loaded-} ]]; then
        builtin source "$__harf_script" && __harf_precmd
    fi
    unset __harf_script
}
typeset -ga precmd_functions
precmd_functions+=(__harf_init)
