# fish 4 emits OSC 133 itself when prompt marking is enabled.
if not status test-feature mark-prompt 2>/dev/null
    function __xst_command_started --on-event fish_preexec
        builtin printf '\e]133;C\a' > /dev/tty
    end
    function __xst_command_finished --on-event fish_postexec
        builtin printf '\e]133;D;%d\a' $status > /dev/tty
    end
end
