# ABOUTME: Bash completion script for cs (Claude Code session manager)
# ABOUTME: Provides tab-completion for session names, commands, and subcommands

_cs_completions() {
    local cur prev words cword
    _init_completion 2>/dev/null || {
        cur="${COMP_WORDS[COMP_CWORD]}"
        prev="${COMP_WORDS[COMP_CWORD-1]}"
        words=("${COMP_WORDS[@]}")
        cword=$COMP_CWORD
    }

    # Global flags
    local global_flags="-tui -list -ls -adopt -remove -rm -whoami -who -secrets -checkpoint -narrative -queue -msg -spawn -conversations -search -statusline -config -detect-theme -shell-init -doctor -diag -update -uninstall -help -h -version -v -live -usage -status -vet-session -tag -archive -unarchive -encrypt"

    # Secrets subcommands
    local secrets_cmds="set store get list ls delete rm purge rename export export-file import-file migrate migrate-backend backend age"

    # Secrets options
    local secrets_flags="--session --replace --allow-unsigned --redact --from --delete-source --no-newline --help"

    # Checkpoint subcommands
    local checkpoint_cmds="list show"
    local narrative_cmds="rotate"

    # Queue subcommands
    local queue_cmds="add accept list ls rm clear start log"

    # Tag subcommands
    local tag_cmds="add rm list"

    # Update subcommands
    local update_cmds="--check -c --force -f"

    # Session-level options
    local session_opts="-secrets -queue -msg -narrative -conversations -config -usage -tag -features -finish --force --resume --codex --remote --permission-mode --panes --no-panes"

    # Get list of session names. cs owns the definition of a session, including
    # which symlinks and marker directories count; asking it keeps this script
    # from drifting out of step with `cs -list`.
    _cs_sessions() {
        command cs -complete sessions 2>/dev/null
    }

    # Append the session names that prefix-match $1 to COMPREPLY. Names are matched
    # as data with a case glob rather than fed to `compgen -W`, whose word list is
    # split on IFS and expanded: an unquoted name with a space would split into
    # pieces and one with a star would pathname-expand against the cwd.
    _cs_add_session_matches() {
        local cur="$1" line
        while IFS= read -r line; do
            [ -n "$line" ] || continue
            case "$line" in
                "$cur"*) COMPREPLY+=("$line") ;;
            esac
        done < <(_cs_sessions)
    }

    # Determine context based on previous words
    local in_secrets=false
    local in_update=false
    local in_checkpoint=false
    local in_queue=false
    local in_narrative=false
    local in_tag=false
    local in_list=false
    local has_session=false
    local after_remove=false
    local after_adopt=false
    local after_archive=false

    for ((i=1; i < cword; i++)); do
        case "${words[i]}" in
            -secrets)
                in_secrets=true
                in_update=false
                in_checkpoint=false
                in_queue=false
                in_tag=false
                in_list=false
                in_narrative=false
                ;;
            -update)
                in_update=true
                in_secrets=false
                in_checkpoint=false
                in_queue=false
                in_tag=false
                in_list=false
                in_narrative=false
                ;;
            -checkpoint)
                in_checkpoint=true
                in_secrets=false
                in_update=false
                in_queue=false
                in_tag=false
                in_list=false
                in_narrative=false
                ;;
            -queue)
                in_queue=true
                in_secrets=false
                in_update=false
                in_checkpoint=false
                in_tag=false
                in_list=false
                in_narrative=false
                ;;
            -narrative)
                in_narrative=true
                in_secrets=false
                in_update=false
                in_checkpoint=false
                in_queue=false
                in_tag=false
                in_list=false
                ;;
            -tag)
                in_tag=true
                in_secrets=false
                in_update=false
                in_checkpoint=false
                in_queue=false
                in_list=false
                in_narrative=false
                ;;
            -list|-ls)
                in_list=true
                in_secrets=false
                in_update=false
                in_checkpoint=false
                in_queue=false
                in_tag=false
                in_narrative=false
                ;;
            -remove|-rm)
                after_remove=true
                ;;
            -adopt)
                after_adopt=true
                ;;
            -archive|-unarchive|-encrypt)
                after_archive=true
                ;;
            -*)
                # Other flags don't change context
                ;;
            *)
                # A non-flag word that's not a subcommand is likely a session name
                if ! $in_secrets && ! $after_remove && ! $after_adopt && ! $in_update && ! $in_checkpoint && ! $in_queue && ! $in_narrative && ! $in_tag && ! $in_list && ! $after_archive; then
                    has_session=true
                fi
                ;;
        esac
    done

    # Context: after -config, global or after a session name: its action,
    # then for get, set and unset a setting's name, which cs itself lists, and
    # for reset its --yes.
    local ci
    for ((ci=1; ci < cword; ci++)); do
        [[ "${words[ci]}" == "-config" ]] || continue
        COMPREPLY=()
        if (( cword == ci + 1 )); then
            COMPREPLY=($(compgen -W "list get set unset reset" -- "$cur"))
        elif (( cword == ci + 2 )); then
            case "${words[ci+1]}" in
                list) COMPREPLY=($(compgen -W "--porcelain" -- "$cur")) ;;
                reset) COMPREPLY=($(compgen -W "--yes" -- "$cur")) ;;
                get|set|unset) COMPREPLY=($(compgen -W "$(command cs -config list --porcelain 2>/dev/null | cut -f1)" -- "$cur")) ;;
            esac
        fi
        return
    done

    # Context: global `cs -msg <session>` / `cs -spawn <session>` — the first arg
    # is a session name (the mail target, or the session to open in tmux). Only
    # the first positional; later -msg args are free-text body.
    if [[ $cword -eq 2 && ( "${words[1]}" == "-msg" || "${words[1]}" == "-spawn" ) ]]; then
        COMPREPLY=()
        # Reserved first words name a command rather than a target session, so
        # they complete alongside the session names.
        if [[ "${words[1]}" == "-msg" ]]; then
            COMPREPLY=( $(compgen -W "log thread --reply --codex" -- "$cur") )
        fi
        _cs_add_session_matches "$cur"
        return
    fi

    # Context: after -adopt. A new session name completes nothing; --yes
    # answers the re-adopt question, and --worktrees, only as the first word,
    # registers Claude Code's worktrees instead.
    if $after_adopt; then
        COMPREPLY=()
        case "$cur" in
            -*)
                if [[ "${words[cword-1]}" == "--worktrees" ]]; then
                    COMPREPLY=($(compgen -W "--dry-run" -- "$cur"))
                elif [[ "${words[cword-1]}" == "-adopt" ]]; then
                    COMPREPLY=($(compgen -W "--worktrees --yes" -- "$cur"))
                else
                    COMPREPLY=($(compgen -W "--yes" -- "$cur"))
                fi
                ;;
        esac
        return
    fi

    # Context: after -remove/-rm, complete with session names. These verbs take
    # several names, so every positional past the flag completes, not just the
    # first.
    if $after_remove; then
        COMPREPLY=()
        case "$cur" in
            -*) COMPREPLY=($(compgen -W "--force -f --delete-files" -- "$cur")) ;;
            *) _cs_add_session_matches "$cur" ;;
        esac
        return
    fi

    # Context: after -archive/-unarchive, complete with session names (multi-name).
    if $after_archive; then
        COMPREPLY=()
        _cs_add_session_matches "$cur"
        return
    fi

    # Context: after -update, complete with update subcommands
    if $in_update; then
        COMPREPLY=($(compgen -W "$update_cmds" -- "$cur"))
        return
    fi

    # Context: after -secrets, complete with secrets subcommands, or with the
    # options cs-secrets takes once the word starts with a dash
    if $in_secrets; then
        case "$cur" in
            -*) COMPREPLY=($(compgen -W "$secrets_flags" -- "$cur")) ;;
            *) COMPREPLY=($(compgen -W "$secrets_cmds" -- "$cur")) ;;
        esac
        return
    fi

    # Context: after -tag, complete with tag subcommands
    if $in_tag; then
        COMPREPLY=($(compgen -W "$tag_cmds" -- "$cur"))
        return
    fi

    # Context: after -list/-ls, offer the --tag filter
    if $in_list; then
        COMPREPLY=($(compgen -W "--tag --archived" -- "$cur"))
        return
    fi

    # Context: after -checkpoint, complete with checkpoint subcommands
    if $in_checkpoint; then
        COMPREPLY=($(compgen -W "$checkpoint_cmds" -- "$cur"))
        return
    fi

    # Context: after -queue, complete with queue subcommands
    if $in_queue; then
        COMPREPLY=($(compgen -W "$queue_cmds" -- "$cur"))
        return
    fi

    # Context: after -narrative (global or session-scoped), its one subcommand
    if $in_narrative; then
        COMPREPLY=($(compgen -W "$narrative_cmds" -- "$cur"))
        return
    fi

    # Context: after session name, complete with session options
    if $has_session; then
        COMPREPLY=($(compgen -W "$session_opts" -- "$cur"))
        return
    fi

    # First argument: session names and global flags. Offer both, so that a bare
    # `cs <TAB>` answers "what can I type here" in full. A leading dash rules out
    # every session name, so skip the enumeration entirely in that case.
    if [[ $cword -eq 1 ]]; then
        COMPREPLY=($(compgen -W "$global_flags" -- "$cur"))
        if [[ "$cur" != -* ]]; then
            _cs_add_session_matches "$cur"
        fi
        return
    fi

    # Default: no completions
    COMPREPLY=()
}

# Register the completion function
complete -F _cs_completions cs
