# ABOUTME: Estimate a conversation's window, recent token growth and rotation marks.
# ABOUTME: The status line runs on every repaint, so use only Bash builtins and return through globals.

# The integer percentage is too coarse below 30%. Above that threshold,
# round the implied window to the nearest 100k tokens.
cs_marks_window() {  # current percentage -> _MARKS_WINDOW
    [ "$#" -eq 2 ] || return 1
    case "$1" in ''|*[!0123456789]*) return 1 ;; esac
    case "$2" in ''|*[!0123456789]*) return 1 ;; esac
    local pct=$((10#$2))
    if (( pct < 30 )); then
        _MARKS_WINDOW=""
    else
        _MARKS_WINDOW=$(( (10#$1 * 100 / pct + 50000) / 100000 * 100000 ))
    fi
}

# Use at most 30 steps. Insertion sort keeps this small sample in order
# without spawning sort. A drop in usage counts as a zero-growth step.
cs_marks_g() {  # oldest to newest token counts -> _MARKS_G
    local sample previous growth i m=0
    local -a steps=()
    for sample in "$@"; do
        case "$sample" in ''|*[!0123456789]*) return 1 ;; esac
    done
    if (( $# < 6 )); then
        _MARKS_G=20000
        return 0
    fi
    if (( $# > 31 )); then shift "$(( $# - 31 ))"; fi
    previous=$((10#$1))
    shift
    for sample in "$@"; do
        growth=$((10#$sample - previous))
        previous=$((10#$sample))
        if (( growth < 0 )); then growth=0; fi
        i=$m
        # Bash 3.2 resolves array subscripts before arithmetic short-circuiting.
        while (( i > 0 )) && (( steps[i-1] > growth )); do
            steps[i]=${steps[i-1]}
            i=$((i - 1))
        done
        steps[i]=$growth
        m=$((m + 1))
    done
    _MARKS_G=${steps[(m-1)*9/10]}
}

# Reserve handoff space below the compaction estimate and allow five
# growth steps before it. Test the most urgent mark first if marks overlap.
cs_marks_compute() {  # current window handoff growth -> marks and verdict
    [ "$#" -eq 4 ] || return 1
    case "$1" in ''|*[!0123456789]*) return 1 ;; esac
    case "$2$3" in *[!0123456789]*) return 1 ;; esac
    case "$4" in ''|*[!0123456789]*) return 1 ;; esac
    if [ -z "$2" ]; then
        _MARKS_A=- _MARKS_HEADS_UP=- _MARKS_ROTATE=- _MARKS_FORCED=- _MARKS_VERDICT=ok
        return 0
    fi
    # A window that rounds to 0 would put every mark below zero and force a rotation.
    (( 10#$2 > 0 )) || return 1
    local current=$((10#$1)) a=$((10#$2 * 92 / 100)) handoff=$((10#${3:-40000}))
    local base heads_up rotate forced
    if (( handoff < 20000 )); then handoff=20000; fi
    forced=$((a - handoff))
    base=$((forced - 5 * 10#$4))
    rotate=$((base > a / 2 ? base : a / 2))
    heads_up=$((base - 60000 > a * 2 / 5 ? base - 60000 : a * 2 / 5))
    _MARKS_A=$a
    _MARKS_HEADS_UP=$((heads_up < 400000 ? heads_up : 400000))
    _MARKS_ROTATE=$((rotate < 600000 ? rotate : 600000))
    _MARKS_FORCED=$((forced < 800000 ? forced : 800000))
    if (( current >= _MARKS_FORCED )); then _MARKS_VERDICT=forced
    elif (( current >= _MARKS_ROTATE )); then _MARKS_VERDICT=rotate
    elif (( current >= _MARKS_HEADS_UP )); then _MARKS_VERDICT=heads-up
    else _MARKS_VERDICT=ok
    fi
}
