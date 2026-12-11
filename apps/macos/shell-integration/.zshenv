# Restore the user's startup directory before zsh reads the remaining login files.
if (( ${+XST_ORIGINAL_ZDOTDIR} )); then
    export ZDOTDIR=$XST_ORIGINAL_ZDOTDIR
    unset XST_ORIGINAL_ZDOTDIR
else
    unset ZDOTDIR
fi
if [[ -r ${ZDOTDIR-$HOME}/.zshenv && ${ZDOTDIR-$HOME}/.zshenv != ${(%):-%N} ]]; then
    builtin source "${ZDOTDIR-$HOME}/.zshenv"
fi

_xst_command_started() { builtin printf '\033]133;C\007' > /dev/tty; }
_xst_command_finished() {
    builtin printf '\033]133;D;%d\007' "$?" > /dev/tty
    if [[ -o promptpercent && $PROMPT != *$'\e]133;A'* ]]; then
        PROMPT=$'%{\e]133;A\a%}'"$PROMPT"$'%{\e]133;B\a%}'
    fi
}
typeset -ga preexec_functions precmd_functions
preexec_functions+=(_xst_command_started)
precmd_functions+=(_xst_command_finished)
