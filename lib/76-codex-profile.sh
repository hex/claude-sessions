# ABOUTME: Keep cs's hook definitions in Codex's per-profile TOML file.
# ABOUTME: Codex writes project and hook trust records into the same file.

_codex_profile_file() {
    printf '%s\n' "${CODEX_HOME:-$HOME/.codex}/cs.config.toml"
}

_codex_hook_file() {
    printf '%s\n' "${CS_CLAUDE_DIR:-$HOME/.claude}/hooks/cs/codex-hook.sh"
}

# The command goes through two parsers. Quote for the shell first, then
# encode the command as a TOML basic string. Codex trusts the definition.
_codex_profile_block() {
    jq -nr --arg script "$(_codex_hook_file)" '
        ($script | @sh) as $path |
        "# cs wrote these Codex hooks",
        "[[hooks.SessionStart]]",
        "[[hooks.SessionStart.hooks]]",
        "type = \"command\"",
        ("command = " + ($path + " session-start" | @json)),
        "timeout = 10", "",
        "[[hooks.UserPromptSubmit]]",
        "[[hooks.UserPromptSubmit.hooks]]",
        "type = \"command\"",
        ("command = " + ($path + " user-prompt" | @json)),
        "timeout = 10", "",
        "[[hooks.PreToolUse]]",
        "matcher = \"apply_patch\"",
        "[[hooks.PreToolUse.hooks]]",
        "type = \"command\"",
        ("command = " + ($path + " pre-tool-use" | @json)),
        "timeout = 10", "",
        "[[hooks.PostToolUse]]",
        "matcher = \"apply_patch\"",
        "[[hooks.PostToolUse.hooks]]",
        "type = \"command\"",
        ("command = " + ($path + " post-tool-use" | @json)),
        "timeout = 10", "",
        "[[hooks.Stop]]",
        "[[hooks.Stop.hooks]]",
        "type = \"command\"",
        ("command = " + ($path + " stop" | @json)),
        "timeout = 10", "",
        "[[hooks.SessionEnd]]",
        "[[hooks.SessionEnd.hooks]]",
        "type = \"command\"",
        ("command = " + ($path + " session-end" | @json)),
        "timeout = 3"'
}

_codex_profile() {  # ensure, remove or check
    local file block
    file=$(_codex_profile_file)
    case "$file$(_codex_hook_file)" in
        *[[:cntrl:]]*) echo "cs: Codex profile or hook path contains a control character" >&2; return 1 ;;
    esac
    block=$(_codex_profile_block) || return 1
    # A shell variable would strip trailing newlines from somebody else's
    # settings. Keep the bytes in Perl through the same-directory rename.
    perl - "$1" "$file" "$block" <<'PERL' || return 1
use strict;
use warnings;
use File::Basename qw(dirname);
use File::Temp;
use Fcntl qw(O_RDONLY O_NOFOLLOW);
my ($action, $file, $block) = @ARGV;
my $dir = dirname($file);
die "cs: missing Codex directory $dir\n" unless -d $dir;
die "cs: $file is a symlink\n" if -l $file;
my $exists = -e $file;
my $mode = 0600;
my $bytes = "";
if ($exists) {
    die "cs: $file is not a regular file\n" unless -f $file;
    sysopen my $in, $file, O_RDONLY | O_NOFOLLOW or die "cs: open $file: $!\n";
    my @info = stat $in or die "cs: stat $file: $!\n";
    $mode = $info[2] & 07777;
    local $/;
    $bytes = <$in> // die "cs: read $file: $!\n";
    close $in or die "cs: close $file: $!\n";
}
# Mark the separator only when cs supplied a missing line ending.
my $separator = "\n# cs supplied the preceding newline\n";
# Text on the line after the block still needs that line ending.
my $found = $bytes =~ s/\Q$separator$block\E\n(?=.)/\n/
    || $bytes =~ s/(?:\Q$separator\E|^)\Q$block\E(?:\n|\z)//m;
die "cs: $file contains a different codex-hook.sh definition. Delete it there by hand.\n"
    if index($bytes, "codex-hook.sh") >= 0;
if ($action eq "check") {
    exit($found ? 0 : 1);
}
if ($action eq "ensure") {
    exit 0 if $found;
    $bytes .= $separator if length($bytes) && $bytes !~ /\n\z/;
    $bytes .= "$block\n";
} else {
    exit 0 unless $found;
    # Keep unfamiliar sections and keys, even inside a Codex table.
    my $table = "";
    my $keep = 0;
    for (split /\n/, $bytes) {
        next if /^\s*(?:#|$)/;
        if (/^\s*\[(projects|hooks\.state)\."(?:[^"\\]|\\.)+"\]\s*$/) {
            $table = $1;
            next;
        }
        if (/^\s*\[hooks\.state\]\s*$/) { $table = ""; next }
        next if $table eq "projects" && /^\s*trust_level\s*=\s*"[^"]*"\s*$/;
        next if $table eq "hooks.state" && /^\s*trusted_hash\s*=\s*"[^"]*"\s*$/;
        $keep = 1;
        last;
    }
    unless ($keep) {
        unlink $file or die "cs: remove $file: $!\n";
        exit 0;
    }
}
my $out = File::Temp->new(DIR => $dir);
print {$out} $bytes or die "cs: write $file: $!\n";
$out->flush or die "cs: flush temporary profile for $file: $!\n";
chmod $mode, $out or die "cs: set permissions for $file: $!\n";
close $out or die "cs: close temporary profile for $file: $!\n";
rename $out->filename, $file or die "cs: replace $file: $!\n";
PERL
}

_codex_profile_ensure() { _codex_profile ensure; }
_codex_profile_remove() { _codex_profile remove; }
