#!/usr/bin/env bash
# ABOUTME: Recheck a Stop notice against the lead's context and transcript.
# ABOUTME: Exit 0 to proceed, 1 for a stale suggestion, 2 for missing evidence.
set -euo pipefail

allow() { echo "Rotation allowed. $1"; exit 0; }
refuse() { echo "Rotation refused. $1"; exit 1; }
defer() { echo "Rotation deferred. $1"; exit 2; }
invalid() { defer "The nudge record is missing or invalid."; }
unreadable() { defer "The transcript is incomplete or unreadable."; }

case ${1:-} in
    --nudge=*) token=${1#--nudge=} ;;
    *) allow "No nudge to check." ;;
esac
[ -n "${CLAUDE_SESSION_META_DIR:-${CLAUDE_SESSION_DIR:-}}" ] || defer "The lead conversation is unknown."
meta=${CLAUDE_SESSION_META_DIR:-${CLAUDE_SESSION_DIR}/.cs}
dir="$meta/local"
id=$(awk '/^claude_session_id:/ {print $2; exit}' "$dir/state" 2>/dev/null) || id=""
[ -n "$id" ] || defer "The lead conversation is unknown."
for marker in cs.pressed cs.forced; do
    if [ -f "$dir/$marker" ] && [ "$(cat "$dir/$marker" 2>/dev/null)" = "$id" ]; then
        allow "Pressed or forced rotation."
    fi
done

[[ "$token" =~ ^[a-zA-Z0-9_-]{1,64}\.[1-9][0-9]{0,14}\.[12]$ ]] || invalid
record="$dir/rotate-nudge.$token.json"
[ -f "$record" ] && [ ! -L "$record" ] || invalid
fields=$(jq -ers '
    def integer: type == "number" and . >= 0 and . == floor;
    select(length == 1) | .[0] |
    select((.session_id | type == "string") and
        (.epoch | integer) and (.offset | integer) and
        (.tokens | integer) and (.mark | integer) and .mark <= .tokens and
        (.identity | test("^[0-9]+:[0-9]+$")) and
        (.transcript_path | startswith("/") and (test("[[:cntrl:]]") | not))) |
    [.session_id,.epoch,.mark,.identity,.offset,.transcript_path] | join("\u001f")
' "$record" 2>/dev/null) || invalid
IFS=$'\037' read -r session epoch mark identity offset transcript <<< "$fields"
[ "$session" = "$id" ] || defer "The nudge belongs to another conversation."
[ "$session.$epoch" = "${token%.*}" ] || invalid

# A fallback nudge may have no status-line reading. Only the same
# conversation can supersede its recorded mark before the transcript check.
if [ -f "$dir/context-marks" ] && read -r _ current _ _ _ _ sid 2>/dev/null < "$dir/context-marks" &&
    [ "$sid" = "$id" ] && [[ $current =~ ^[0-9]+$ ]] && (( 10#$current < mark )); then
    refuse "Context is $((10#$current / 1000))k tokens, below the $((mark / 1000))k rotate mark."
fi

# Check and seek on one descriptor. An unterminated line is still being
# written, even if its prefix already parses as a complete JSON object.
[ -f "$transcript" ] || unreadable
compacted=$(
    perl -MIO::Handle -e '
        my ($path, $identity, $offset) = @ARGV;
        open my $fh, "<", $path or exit 1;
        my ($dev, $ino, $size) = (stat $fh)[0,1,7];
        exit 1 unless defined $size && "$dev:$ino" eq $identity && $size >= $offset;
        if ($offset) {
            seek($fh, $offset - 1, 0) or exit 1;
            my $last;
            read($fh, $last, 1) == 1 && $last eq "\n" or exit 1;
        }
        while (my $line = <$fh>) {
            exit 1 unless $line =~ /\n\z/;
            print $line;
        }
        exit 1 if $fh->error;
    ' -- "$transcript" "$identity" "$offset" |
    jq -Rn --arg id "$id" '
        reduce inputs as $line (false;
            ($line | fromjson) as $row |
            . or ($row.type == "system" and $row.subtype == "compact_boundary" and $row.sessionId == $id))
    '
) 2>/dev/null || unreadable
[ "$compacted" = false ] || refuse "The conversation was compacted after the nudge."
allow "The nudge still applies."
