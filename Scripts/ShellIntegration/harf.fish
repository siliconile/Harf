# Source after the prompt theme in an interactive fish.
status is-interactive; or return 0
functions -q __harf_directory; and return 0

function __harf_directory --on-event fish_prompt
    if not set -q __harf_pwd; or test "$__harf_pwd" != "$PWD"
        set -g __harf_pwd "$PWD"
        printf '\e]7;file://%s\a' (string replace -a '%2F' / -- (string escape --style=url -- "$PWD"))
    end
end

# fish 4+ can emit its own OSC 133 markers.
status test-feature mark-prompt 2>/dev/null; and return 0
functions -c fish_prompt __harf_original_prompt; or return 1

function fish_prompt
    set -l previous $status
    printf '\e]133;A\a'
    __harf_restore_status $previous
    __harf_original_prompt
    printf '\e]133;B\a'
end

function __harf_restore_status
    return $argv[1]
end

function __harf_begin --on-event fish_preexec
    if test "$HARF_COMMAND_HISTORY" != 0; and test (string length -- "$argv[1]") -le 2048; and not string match -qr '^[[:space:]]|[[:cntrl:]]' -- "$argv[1]"
        printf '\e]133;C;cmdline_url=%s\a' (string escape --style=url -- "$argv[1]")
    else
        printf '\e]133;C\a'
    end
end

function __harf_end --on-event fish_postexec
    printf '\e]133;D;%d\a' $status
end
