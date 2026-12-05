# bash completion for qev
#
# The shell side is thin: it hands the words typed so far to
# 'qev complete', which names what may stand in place of the last one.
# Nothing here needs updating when commands are added or renamed.
#
# Install (any one of):
#   /usr/local/share/bash-completion/completions/qev     (the package)
#   ~/.local/share/bash-completion/completions/qev       (per user)
#   . completion/qev.bash                                (ad hoc)
#
# Protocol: one candidate per line. A candidate that ends in = is the
# name of a value the user types: no blank follows it.

_qev_complete() {
    local line
    local -a words=("${COMP_WORDS[@]:1:COMP_CWORD}")
    COMPREPLY=()
    # the word after a redirection is a path of the shell, not an argument of the command
    case ${COMP_WORDS[COMP_CWORD-1]} in
        *'>'|*'<'|'>&'|'>|') compopt -o default 2>/dev/null; return ;;
    esac
    while IFS= read -r line; do
        case $line in
            ''|*' '*) ;;
            *=)       compopt -o nospace 2>/dev/null; COMPREPLY+=("$line") ;;
            *)        COMPREPLY+=("$line") ;;
        esac
    done < <(qev complete "${words[@]}" 2>/dev/null)
}

complete -F _qev_complete qev
