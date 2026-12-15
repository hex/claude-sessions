#!/usr/bin/env bash
# ABOUTME: Recheck a Stop notice against the lead's context and transcript.
# ABOUTME: Exit 0 to proceed, 1 for a stale suggestion, 2 for missing evidence.
set -euo pipefail

allow() { echo "Rotation allowed. $1"; exit 0; }
refuse() { echo "Rotation refused. $1"; exit 1; }
defer() { echo "Rotation deferred. $1"; exit 2; }
invalid() { defer "The nudge record is missing or invalid."; }
inconsistent() { defer "The context reading is inconsistent."; }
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
        (.pct | integer) and (.mark | integer) and .mark <= .pct and .pct <= 100 and
        (.identity | test("^[0-9]+:[0-9]+$")) and
        (.transcript_path | startswith("/") and (test("[[:cntrl:]]") | not))) |
    [.session_id,.epoch,.mark,.identity,.offset,.transcript_path] | join("\u001f")
' "$record" 2>/dev/null) || invalid
IFS=$'\037' read -r session epoch mark identity offset transcript <<< "$fields"
[ "$session" = "$id" ] || defer "The nudge belongs to another conversation."
[ "$session.$epoch" = "${token%.*}" ] || invalid

pct=$(cat "$dir/context-pct" 2>/dev/null) || inconsistent
stamp=$(cat "$dir/context-pct.at" 2>/dev/null) || inconsistent
[[ "$pct" =~ ^(0|[1-9][0-9]?|100)$ && "${stamp% *}" =~ ^[1-9][0-9]{0,14}$ ]] || inconsistent
[ "$stamp" = "${stamp% *} $pct" ] && [ "${stamp% *}" -ge "$epoch" ] || inconsistent
[ "$pct" -ge "$mark" ] || refuse "Context is $pct%, below the $mark% nudge mark."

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
