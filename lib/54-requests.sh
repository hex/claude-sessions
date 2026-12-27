# ABOUTME: A worker submits one bounded request under its launch and sequence.
# ABOUTME: Only the trusted runner owns accepted bytes and receipts.

# Use a single codec on both sides. A canonical re-encoding rejects duplicate
# keys, trailing input and ambiguous JSON. No shell substitution of path bytes.
_request_codec() {
    local -a runner=(perl)
    case "$1" in
        apply|cleanup|verify) runner=(sandbox-exec -f "$8/restore${9:+.$9}.sb" perl) ;;
    esac
    "${runner[@]}" -Mstrict -Mwarnings -MJSON::PP -MDigest::SHA -MFcntl=:DEFAULT,:mode -MCwd=realpath -MFile::Temp=tempfile -MEncode=decode,encode,FB_CROAK -e '
        my ($mode,$slot,$top,$launch,$gen,$seq,$action,@args)=@ARGV;
        my $limit=1048576;
        my $json=JSON::PP->new->utf8->canonical->allow_nonref->max_depth(5);
        # Do not let an earlier syscall errno become the validation exit.
        sub reject { print STDERR $_[0]; exit 255 }
        sub bounded {
            my ($fh)=@_;
            my $buf="";
            while (1) {
                my $n=sysread $fh,$buf,65536,length $buf;
                die "request read failed\n" unless defined $n;
                last unless $n;
                die "oversized request\n" if length($buf)>$limit;
            }
            return $buf;
        }
        sub regular {
            my ($path,$receipt_dir)=@_;
            sysopen(my $fh,$path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or reject("missing or linked input\n");
            my @s=stat $fh;
            die "invalid request file\n" unless @s && S_ISREG($s[2]) && $s[4]==$<;
            if ($s[3]!=1) {
                # Only a protected receipt can retain its second staging
                # name after link succeeded and before unlink ran.
                die "hard links are not supported\n" unless defined $receipt_dir && $s[3]==2;
                opendir my $dh,$receipt_dir or die "cannot inspect receipt directory: $!\n";
                my $matched=0;
                for my $name (readdir $dh) {
                    next unless $name =~ /\Areceipt\.tmp\.[A-Za-z0-9]{6}\z/;
                    my @other=lstat "$receipt_dir/$name";
                    $matched=1 if @other && $other[0]==$s[0] && $other[1]==$s[1];
                }
                die "unknown receipt alias\n" unless $matched || (stat $fh)[3]==1;
            }
            return $fh;
        }
        sub paths {
            my $buf=bounded(shift);
            reject("truncated path list\n") if length($buf) && $buf !~ /\0\z/;
            my @p=split /\0/,$buf,-1;
            pop @p;
            return [map {decode("UTF-8",$_,FB_CROAK)} @p];
        }
        # A path no commit may name: not a string, or with a NUL, or with an
        # empty, ., .. or .git component.
        sub unsafe_path {
            my $p=shift;
            return ref($p) || !defined($p) || $p =~ m{(?:^|/)(?:\.{0,2}|\.git)(?:/|$)|\0}i;
        }
        sub proof {
            my ($root,$paths,$logical,$planned_mode,$proofs)=@_;
            my $sha=Digest::SHA->new(256);
            for my $p (@$paths) {
                die "invalid relative path\n" if unsafe_path($p);
                # Filesystem arguments are bytes. Recovery names already come from Git.
                my $bytes=utf8::is_utf8($p) ? encode("UTF-8","$p",FB_CROAK) : $p;
                my $file="$root/$bytes";
                my $dir=$file;
                while ($dir ne $root) {
                    die "linked path\n" if -l $dir && ($dir ne $file || $action ne "commit");
                    $dir =~ s{/[^/]+\z}{} or die "invalid path ancestor\n";
                }
                my @observed=($json->encode($logical // $p));
                if (-l $file) {
                    my $target=readlink($file);
                    die "cannot read link\n" unless defined $target;
                    push @observed,"link",Digest::SHA::sha256($target);
                } elsif (!-e $file) {
                    die "cannot inspect $file: $!\n" unless $!{ENOENT};
                    push @observed,"deleted";
                } else {
                    my $fh=regular($file);
                    push @observed,$planned_mode // (stat $fh)[2],Digest::SHA->new(256)->addfile($fh)->digest;
                }
                # The aggregate and each plan entry attest to the same read.
                $sha->add(@observed);
                push @$proofs,Digest::SHA::sha256_hex(@observed) if $proofs;
            }
            return $sha->hexdigest;
        }
        my $id="$launch.$seq";
        # A receipt carries its operation ID separately. Direct callers need
        # it in the diagnostic. Perl otherwise exits with the last errno.
        local $SIG{__DIE__}=sub {
            return if $^S;
            my $cause=shift;
            $cause="cannot complete $mode: $!\n" if $cause =~ /^Died at -e line /;
            print STDERR ($mode =~ /^(?:stage|apply|prepare)$/ ? "" : "$id: "),$cause;
            exit 1;
        };
        die "invalid slot\n" unless $launch =~ /\A[A-Za-z0-9_-]{1,128}\z/ && $seq =~ /\A[1-9][0-9]{0,8}\z/
            && -d $top && realpath($top) eq $top;
        if ($mode eq "retire") {
            # Only a missing final component is harmless. Pin each parent
            # before looking up the next name so a link cannot hide the slot.
            die "invalid slot\n" unless $slot =~ m{\A/} && $slot !~ m{/(?:\.{0,2})(?:/|\z)};
            chdir "/" or die;
            my @parts=split m{/},substr($slot,1);
            while (@parts) {
                my $part=shift @parts;
                sysopen(my $dir,$part,O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or do {
                    exit 0 if !@parts && $!{ENOENT};
                    die "invalid slot\n";
                };
                die "invalid slot\n" unless -d $dir && chdir $dir;
            }
            die "invalid slot\n" unless realpath($slot) eq $slot;
            for my $suffix ("",".resume",".ack") {
                unlink("$id$suffix") or $!{ENOENT} or die "cannot retire $id$suffix\n";
            }
            exit;
        }
        die "invalid slot\n" unless $mode =~ /\A(?:cleanup|verify|progress)\z/ || (-d $slot && realpath($slot) eq $slot);
        my $dest="$slot/$id";
        my %r=(version=>1,launch=>$launch,generation=>$gen,sequence=>0+$seq,action=>$action);
        delete $r{generation} if $action eq "group";
        # Both directions use the same schema. The caller supplies the launch
        # and sequence, so a canonical comparison also binds the slot name.
        sub group_fields {
            my ($verb,$f)=@_;
            my %schema=(
                "job-new"=>[qw(member mode writes self fenced brief)],
                spawn=>[qw(name tasks brief)], "job-send"=>["id"], "job-close"=>[qw(id as)], add=>[qw(member consent)],
                open=>["member"], rm=>["member"], list=>[], "mail-read"=>[], msg=>[qw(to kind reply body)],
                commit=>[qw(job message paths leave dirty shared)], task=>[qw(member body)],
                mark=>[qw(kind value)], "task-archive"=>[qw(op store)]
            );
            my $bad="invalid group request\n";
            my $run=defined($verb) && $verb eq "job-new" && ref($f) eq "HASH" && exists $f->{route};
            push @{$schema{"job-new"}},qw(route task) if $run;
            die $bad unless defined $verb && !ref($verb) && $schema{$verb} &&
                ref($f) eq "HASH" && keys(%$f)==@{$schema{$verb}};
            my $string=sub { defined $_[0] && !ref($_[0]) &&
                $json->encode($_[0]) =~ /^"/ && $_[0] !~ /\0/ };
            for my $k (@{$schema{$verb}}) {
                my $v=$f->{$k};
                if ($k eq "writes" || $k eq "tasks") {
                    die $bad unless ref($v) eq "ARRAY" && !grep { !$string->($_) } @$v;
                } elsif ($k eq "paths" || $k eq "leave" || $k eq "dirty") {
                    # The path rule of the worker commit envelope.
                    die $bad unless ref($v) eq "ARRAY" &&
                        !grep { !$string->($_) || unsafe_path($_) } @$v;
                } elsif ($k eq "self" || $k eq "fenced" || $k eq "shared") {
                    die $bad unless JSON::PP::is_bool($v);
                } else {
                    die $bad unless $string->($v);
                    die $bad if $k eq "consent" && $v ne "no";
                    die $bad if $k eq "body" && length(encode("UTF-8",$v))>8192;
                    die $bad if $k eq "brief" && length(encode("UTF-8",$v))>65536;
                }
            }
            if ($verb eq "job-send") {
                my $id=$f->{id};
                die $bad unless $id =~ /\A(?!\.{1,2}\z)[A-Za-z0-9._-]{1,40}\z/;
                my $record="$top/.cs/local/jobs/$id/job";
                if (-e $record) {
                    die $bad unless -f $record && !-l $record;
                    open my $fh,"<",$record or die $bad;
                    while (<$fh>) { die $bad if /^route: unattended$/ }
                }
            }
            if ($run) {
                die $bad unless $f->{route} eq "unattended" && $f->{task} =~ /\A(?!\.)[a-zA-Z0-9._-]+\z/ &&
                    $f->{mode} eq "read" && !$f->{self} && !$f->{fenced} && !@{$f->{writes}};
            }
            die $bad if $verb eq "msg" && !length($f->{to}) && !length($f->{reply});
            die $bad if $verb eq "commit" && !(length($f->{job}) && length($f->{message}));
            die $bad if $verb eq "mark" && $f->{kind} !~ /\A(?:handoff|wrapped)\z/;
            die $bad if $verb eq "task-archive" && $f->{op} !~ /\A(?:run|yes|no)\z/;
            @r{qw(verb fields)}=($verb,$f);
        }
        sub snapshot {
            my ($ref,$oid,$verb)=@_;
            die "invalid snapshot identity\n" unless
                $ref =~ m{\Arefs/worktree/cs/session/[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\z} &&
                $oid =~ /\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/ && $verb =~ /\A(?:restore|discard)\z/;
        }
        sub git_read {
            open my $g,"-|","git","--no-replace-objects","--no-optional-locks","-C",$top,@_ or die;
            local $/;
            my $value=<$g>;
            close $g or die "snapshot read failed\n";
            return $value;
        }
        # Spool input before starting Git so neither end can block on a full pipe.
        sub batch_input {
            my ($dir,$bytes)=@_;
            my ($fh)=tempfile(DIR=>$dir,UNLINK=>1);
            print {$fh} $bytes and seek($fh,0,0) and open(STDIN,"<&",$fh)
                or die "cannot prepare Git input: $!\n";
        }
        sub checkout_blobs {
            my ($op,$names,$blobs)=@_;
            batch_input($op,join("",map {"$_\0"} @$names));
            my @attrs=split /\0/,git_read("check-attr","--stdin","-z","--all"),-1;
            my %rules;
            die "invalid checkout attributes\n" if @attrs && (pop(@attrs) ne "" || @attrs%3);
            while (@attrs) {
                my ($path,$attr,$value)=splice @attrs,0,3;
                die "cannot restore $path: filter=$value\n" if $attr eq "filter" && $value ne "unset";
                next unless $attr =~ /\A(?:text|crlf|ident|eol|working-tree-encoding)\z/;
                die "invalid $attr for $path\n" unless $value =~ /\A[A-Za-z0-9._:+-]+\z/;
                $rules{$path}.=" ".($value eq "set" ? $attr : $value eq "unset" ? "-$attr" : "$attr=$value");
            }
            # Inspect raw bytes before encoding can hide a pointer. Never parse
            # converted batch output by object size: Git reports the raw size.
            batch_input($op,join("",map {"$_\n"} @$blobs));
            open my $raw,"-|","git","--no-replace-objects","-C",$top,"cat-file","--batch" or die;
            my $pointer=0;
            for my $oid (@$blobs) {
                my $header=<$raw>;
                die "cannot read snapshot blob $oid\n" unless defined $header && $header =~ /\A\Q$oid\E blob (\d+)\n\z/;
                my $left=$1;
                my $prefix="";
                while ($left) {
                    my $n=read($raw,my $chunk,$left>65536 ? 65536 : $left);
                    die "short snapshot blob $oid\n" unless $n;
                    $prefix.=substr($chunk,0,64-length($prefix)) if length($prefix)<64;
                    $left-=$n;
                }
                die "invalid snapshot blob delimiter\n" unless getc($raw) eq "\n";
                $pointer=1 if $prefix =~ m{\Aversion https://git-lfs\.github\.com/spec/v1\r?\n};
            }
            close $raw or die "snapshot batch read failed\n";
            die "cannot restore an unresolved LFS pointer\n" if $pointer;

            # Freeze effective attributes on private names. The conversion
            # repository has no driver configuration, hooks or mutable rules
            # from the checkout, even if a worker edits attributes after inspection.
            my $config=git_read("-c","cs.restore=true","config","-z","--get-regexp",
                "^(core\\.(autocrlf|eol)|cs\\.restore)\$");
            my @settings;
            for (split /\0/,$config) {
                next if /^cs\.restore\n/;
                die "invalid checkout configuration\n" unless /\A(core\.(?:autocrlf|eol))(?:\n(.*))?\z/;
                push @settings,"-c","$1=".($2 // "true");
            }
            my $work=File::Temp->newdir(DIR=>$op);
            local %ENV=(PATH=>$ENV{PATH},GIT_CONFIG_NOSYSTEM=>1,GIT_CONFIG_GLOBAL=>"/dev/null",
                GIT_ATTR_NOSYSTEM=>1,GIT_NO_REPLACE_OBJECTS=>1,GIT_NO_LAZY_FETCH=>1);
            my @git=("git","-C","$work","-c","core.attributesFile=/dev/null",@settings);
            my $format=length($blobs->[0])==64 ? "sha256" : "sha1";
            system(@git,"init","-q","--template=","--object-format=$format")==0 or die "cannot initialize restore index\n";
            $ENV{GIT_OBJECT_DIRECTORY}="$top/.git/objects";
            open my $attrs,">","$work/.gitattributes" or die;
            my $index="";
            for my $i (0..$#$names) {
                print {$attrs} "blob.$i",($rules{$names->[$i]} // ""),"\n" or die;
                $index.="100644 $blobs->[$i]\tblob.$i\0";
            }
            close $attrs or die;
            batch_input($op,$index);
            system(@git,"update-index","-z","--index-info")==0 or die "cannot prepare restore index\n";
            # Git can write fallback bytes and report an encoding error
            # even on success. Translate its private names while we still
            # have the mapping and keep the warning across interrupted seals.
            my $pid=open(my $messages,"-|");
            die "cannot start checkout-index: $!\n" unless defined $pid;
            if (!$pid) {
                open STDERR,">&",\*STDOUT or die;
                exec @git,"checkout-index","--all" or die;
            }
            my $warning="";
            while (my $line=<$messages>) {
                if ($line =~ s/\A(error: failed to encode \x27)blob\.(\d+)(\x27 from )/$1$names->[$2]$3/) {
                    $warning.=substr($line,0,2048-length $warning) if length($warning)<2048;
                }
                print STDERR $line;
            }
            close $messages or die "cannot convert snapshot files\n";
            open my $diag,">","$op/encoding" or die;
            print {$diag} $warning or die;
            close $diag or die;
            for my $i (0..$#$names) {
                rename("$work/blob.$i","$op/blob.$i") or die "cannot stage $names->[$i]: $!\n";
            }
        }
        sub recovery {
            my ($in,$dir,$member,$op)=@_;
            my ($ref,$oid,$verb)=@$in{qw(ref oid verb)};
            snapshot($ref,$oid,$verb);
            local $ENV{GIT_DIR}="$top/.git";
            local $ENV{GIT_WORK_TREE}=$top;
            local $ENV{GIT_COMMON_DIR}="$top/.git";
            local $ENV{GIT_INDEX_FILE}="$top/.git/index";
            my $prefix=realpath($member);
            die "member outside checkout\n" unless defined $prefix && $prefix =~ s{\A\Q$top\E(?:/|\z)}{};
            $prefix.="/" if length $prefix;
            my $descriptor=bounded(regular("$dir/claim"));
            my @scope;
            while ($descriptor =~ /^write: (.+)$/mg) {
                my $p=$1; $p =~ s{/$}{};
                die "invalid recovery grant\n" if $p =~ m{(?:^|/)(?:\.{0,2}|\.git|\.cs|\.claude)(?:/|$)}i;
                push @scope,":(top,literal)$p";
            }
            die "missing recovery grants\n" unless @scope;
            push @scope,map {":(top,literal)$prefix.cs/$_"} qw(memory plans);
            my $scope=Digest::SHA::sha256_hex(join("",map {"$_\0"} @scope));
            my $msg=git_read("log","-1","--format=%B",$oid);
            die "snapshot policy changed\n" unless $msg =~ /^cs-fence: \Q$gen\E$/m && $msg =~ /^cs-scope: \Q$scope\E$/m;
            my ($session)=$msg =~ /^cs-session: ([a-fA-F0-9-]+)$/m;
            die "snapshot belongs to another conversation\n" unless defined $session &&
                $ref eq "refs/worktree/cs/session/$session" &&
                (!defined($op) || $session eq ($ENV{CS_REQUEST_SESSION} // ""));
            my ($base)=$msg =~ /^cs-base: ([0-9a-f]{40,64})$/m;
            die "missing snapshot base\n" unless $base && $base =~ /\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/;
            die "snapshot moved\n" unless git_read("rev-parse","--verify",$ref) eq "$oid\n";
            die "history changed in recovery scope\n" if length git_read("diff","--no-ext-diff","--no-textconv","--name-only",$base,"HEAD","--",@scope);
            die "index conflict\n" if length git_read("ls-files","-u","--",@scope);
            die "staged changes in recovery scope\n" if length git_read("diff","--cached","--no-ext-diff","--no-textconv","--name-only","HEAD","--",@scope);
            my @items=split /\0/,git_read("diff-tree","--no-renames","--no-commit-id","-r","--raw","--no-abbrev","-z",$base,$oid,"--",@scope);
            my (@names,@blobs,@modes);
            while (@items) {
                my ($raw,$name)=splice @items,0,2;
                my ($bits,$blob,$change)=$raw =~ /^:\d+ (\d+) [0-9a-f]+ ([0-9a-f]+) ([AMD])$/;
                die "unsupported snapshot entry\n" unless defined $change;
                next if $change eq "D";
                die "unsupported snapshot mode\n" unless $bits =~ /^100(?:644|755)$/;
                die "protected path\n" if $name =~ m{(?:^|/)(?:\.git|\.claude|\.cs/(?!memory/|plans/))(?:/|$)}i;
                push @names,$name; push @blobs,$blob; push @modes,$bits;
            }
            die "recovery plan too large\n" if length($json->encode(\@names))+100*@names > $limit;
            my @proofs;
            my $digest=proof($top,\@names,undef,undef,defined($op) ? \@proofs : undef);
            return $digest unless defined $op;
            die "current files changed\n" unless $digest eq $in->{digest};
            die "no restorable files, use discard\n" if !@names && $verb eq "restore";
            checkout_blobs($op,\@names,\@blobs) if $verb eq "restore";
            @names=() if $verb eq "discard";
            open my $plan,">","$op/plan" or die;
            print {$plan} $json->encode([map {[decode("UTF-8","$names[$_]",FB_CROAK),$modes[$_],$proofs[$_]]} 0..$#names]) or die;
            close $plan or die;
        }
        if ($mode eq "resume") {
            # Wake the callback even if the worker has lost its transport copy.
            my ($fh,$stage)=tempfile(".resume.XXXXXXXX",DIR=>$slot,UNLINK=>1);
            close $fh or die;
            rename($stage,"$dest.resume") or die;
            print "queued\n";
            exit;
        }
        if ($mode eq "ack" || $mode eq "check-ack") {
            my $receipt=bounded(regular("$args[0]/$id/receipt","$args[0]/$id"));
            die "foreign acknowledgement\n" unless $json->decode($receipt)->{operation} eq $id;
            my $token=Digest::SHA::sha256_hex($receipt);
            if ($mode eq "check-ack") {
                die "invalid acknowledgement\n" unless bounded(regular("$dest.ack")) eq $token;
            } else {
                my ($fh,$stage)=tempfile(".ack.XXXXXXXX",DIR=>$slot,UNLINK=>1);
                print {$fh} $token or die;
                close $fh or die;
                rename($stage,"$dest.ack") or die;
                print "queued\n";
            }
            exit;
        }
        if ($mode eq "stage") {
            my ($op,$dir,$member)=@args;
            recovery($json->decode(bounded(regular("$op/request"))),$dir,$member,$op);
            exit;
        }
        if ($mode eq "verify") {
            my ($op,$first,$last)=@args;
            my $plan=$json->decode(bounded(regular("$op/plan")));
            exit 1 unless @$plan;
            for my $i (($first || 0)..$last) {
                exit 1 unless -f "$op/applied.$i" && !-l "$op/applied.$i" &&
                    !-e "$op/applying.$i" && !-l "$op/applying.$i";
                my ($name,$bits)=@{$plan->[$i]};
                my $p=encode("UTF-8",$name,FB_CROAK);
                exit 1 unless proof($top,[$p]) eq proof($op,["blob.$i"],$p,oct($bits));
            }
            exit;
        }
        # Each create starts with a complete intent. Only the final intent
        # can lack an identity, and a name alone never authorizes removal.
        sub creations {
            my ($journal,$root,$leaf)=@_;
            my @records;
            my $min=$root;
            my $log=bounded(regular($journal));
            die "truncated restore journal\n" if length($log) && $log !~ /\n\z/;
            for (split /\n/,$log) {
                if (/\A(\d+) (directory|file)\z/) {
                    my ($depth,$kind)=($1,$2);
                    die "invalid restore intent\n" if $depth<$min || $depth>$leaf ||
                        ($kind eq "file") != ($depth==$leaf) || (@records && @{$records[-1]}!=3);
                    push @records,[$depth];
                    $min=$depth+1;
                } elsif (/\Aidentity (\d+) (\d+)\z/ && @records && @{$records[-1]}==1) {
                    push @{$records[-1]},$1,$2;
                } else {
                    die "invalid restore journal\n";
                }
            }
            return @records;
        }
        my $root_depth=scalar split m{/},substr($top,1);
        if ($mode eq "progress") {
            my ($op)=@args;
            my $plan=$json->decode(bounded(regular("$op/plan")));
            my %report=(operation=>$id,state=>"uncertain",applied=>[],remaining=>[],unverified=>[],unidentified=>[]);
            for my $i (0..$#$plan) {
                my $state=-e "$op/applied.$i" ? "applied" :
                    -e "$op/applying.$i" ? "unverified" : "remaining";
                push @{$report{$state}},$plan->[$i][0];
                my $journal="$op/staging.$i";
                next unless -e $journal;
                my @parts=split m{/},$plan->[$i][0];
                $parts[-1]=".restore.$id.$i";
                for my $record (creations($journal,$root_depth,$root_depth+$#parts)) {
                    next if @$record==3;
                    push @{$report{unidentified}},join("/",@parts[0..$record->[0]-$root_depth]);
                }
            }
            print $json->encode(\%report),"\n";
            exit;
        }
        # A stopped child cannot run an END block. Cleanup checks each entry
        # against its journaled device and inode. It cannot detect replacement
        # between mkdir and opening the directory or between lstat and unlink
        # or rmdir. Only an empty directory can be removed by rmdir.
        sub record_create {
            my ($log,$depth,$kind)=@_;
            my $intent="$depth $kind\n";
            syswrite($log,$intent)==length($intent) or die;
        }
        sub remember {
            my ($log,$file)=@_;
            my @s=stat $file;
            die "cannot identify restore stage\n" unless @s;
            my $record="identity $s[0] $s[1]\n";
            syswrite($log,$record)==length($record) or die;
        }
        sub descend {
            my ($parts,$name,$log,$recorded)=@_;
            chdir "/" or die;
            my $depth=0;
            for my $part (@$parts) {
                die "unsafe directory\n" if $part =~ /\A\.{0,2}\z/;
                my $created=$log && !-e $part;
                if ($created) {
                    record_create($log,$depth,"directory");
                    mkdir $part or die "cannot open restore directory: $name\n";
                }
                my $parent;
                unless (sysopen($parent,$part,O_RDONLY|O_NOFOLLOW|O_NONBLOCK)) {
                    return 0 if $!{ENOENT} && $recorded && $recorded->{$depth};
                    die "cannot open restore directory: $name\n";
                }
                -d $parent && chdir $parent or die "cannot open restore directory: $name\n";
                remember($log,$parent) if $created;
                ++$depth;
            }
            return 1;
        }
        if ($mode eq "cleanup" || $mode eq "apply") {
            my ($op,$first,$last)=@args;
            $first ||= 0;
            my $plan=$json->decode(bounded(regular("$op/plan")));
            ENTRY: for my $i ($first..$last) {
                my $journal="$op/staging.$i";
                next if $mode eq "cleanup" && !-e $journal;
                my ($name,$bits,$digest)=@{$plan->[$i]};
                $name=encode("UTF-8",$name,FB_CROAK);
                my @parts=split m{/},substr("$top/$name",1);
                my $path=pop @parts;
                my $stage=".restore.$id.$i";
                if ($mode eq "cleanup") {
                    my @records=creations($journal,$root_depth,scalar @parts);
                    my %recorded=map { $_->[0] => 1 } @records;
                    for (reverse @records) {
                        my ($depth,$dev,$ino)=@$_;
                        my $leaf=$depth==@parts ? $stage : $parts[$depth];
                        descend([@parts[0..$depth-1]],$name,undef,\%recorded) or next;
                        my @s=lstat $leaf;
                        next if !@s && $!{ENOENT};
                        next ENTRY if @s && !defined $dev;
                        die "restore stage replaced: $name\n" unless @s && $dev==$s[0] && $ino==$s[1];
                        if ($depth==@parts) { unlink $leaf or die }
                        else { rmdir $leaf or $!{ENOTEMPTY} or die }
                    }
                    unlink $journal or die;
                    next;
                }
                my $src=regular("$op/blob.$i");
                # Pin each directory before descending. All worktree writes
                # use single relative components from the pinned directory.
                sysopen(my $log,$journal,O_CREAT|O_EXCL|O_WRONLY,0600) or die;
                descend(\@parts,$name,$log);
                record_create($log,scalar @parts,"file");
                sysopen(my $fh,$stage,O_CREAT|O_EXCL|O_WRONLY,0600) or die;
                remember($log,$fh);
                close $log or die;
                while (read $src,my $chunk,65536) { print {$fh} $chunk or die }
                die unless eof $src;
                chmod(oct($bits)&0777,$fh) or die;
                close $fh or die;
                # Check the entire plan, including later profiles, before
                # the first rename. Still recheck each leaf as we reach it.
                if (!$i) {
                    for my $entry (@$plan) {
                        my $p=encode("UTF-8","$entry->[0]",FB_CROAK);
                        die "file changed before restore: $p\n" unless proof($top,[$p]) eq $entry->[2];
                    }
                }
                unless (eval { proof(".",[$path],$name) eq $digest }) {
                    my $reason=$@ || "file changed before restore";
                    chomp $reason;
                    die "$reason: $name\n";
                }
                sysopen(my $marker,"$op/applying.$i",O_CREAT|O_EXCL|O_WRONLY,0600) or die;
                close $marker or die;
                rename($stage,$path) or die;
                rename("$op/applying.$i","$op/applied.$i") or die;
                unlink $journal or die;
            }
            exit;
        }
        if ($mode eq "prepare") {
            my $op=$args[0];
            my $in=$json->decode(bounded(regular("$op/request")));
            reject("content changed since submission\n") unless proof($top,$in->{paths}) eq $in->{digest};
            my @opts=("--job",$in->{job},"-m",$in->{message},"--leave-file","$op/leave");
            push @opts,"--accept-head" if $in->{head};
            push @opts,"--accept-shared" if $in->{shared};
            push @opts,("--include-dirty",$_) for @{$in->{dirty}};
            for my $field (qw(paths leave opts)) {
                open my $fh,">:encoding(UTF-8)","$op/$field" or die;
                print {$fh} $_,"\0" for $field eq "opts" ? @opts : @{$in->{$field}};
                close $fh or die;
            }
            exit;
        }
        if ($mode eq "accept") {
            my ($journal,$job)=@args;
            die "invalid journal\n" unless -d $journal && realpath($journal) eq $journal;
            my $bytes=bounded(regular($dest));
            my $op="$journal/$id";
            {
                my $in=eval { $json->decode($bytes) };
                if ($action eq "group") {
                    die "invalid request JSON\n" unless ref($in) eq "HASH";
                    die "unsupported action ".$json->encode($in->{action})."\n"
                        unless ($in->{action} // "") eq "group";
                    group_fields(@$in{qw(verb fields)});
                    die "invalid group request\n" unless $json->encode(\%r) eq $bytes;
                } elsif (ref($in) ne "HASH") {
                    reject("invalid request JSON\n");
                } elsif (($in->{action} // "") !~ /\A(?:commit|recover|report)\z/) {
                    die "unsupported action ".$json->encode($in->{action})."\n";
                } elsif (($in->{job} // "") ne $job) {
                    reject("foreign request\n");
                } elsif (($in->{action} // "") eq "report") {
                    @r{qw(action job message)}=("report",$job,$in->{message});
                    die "invalid report\n" unless defined $r{message} && !ref($r{message}) &&
                        $json->encode($r{message}) =~ /^"/ && length($r{message}) &&
                        $r{message} !~ /\0/ && length(encode("UTF-8",$r{message})) <= 2048 &&
                        $json->encode(\%r) eq $bytes;
                } elsif (($in->{action} // "") eq "recover") {
                    @r{qw(action job ref oid verb digest)}=@$in{qw(action job ref oid verb digest)};
                    snapshot(@r{qw(ref oid verb)});
                    die "invalid recovery\n" unless $r{digest} =~ /\A[a-f0-9]{64}\z/ && $json->encode(\%r) eq $bytes;
                } else {
                    $r{action}="commit";
                    for my $field (qw(paths leave dirty)) {
                        my $list=$in->{$field};
                        die "bad list\n" unless ref($list) eq "ARRAY";
                        for (@$list) {
                            die "bad path\n" if unsafe_path($_);
                        }
                        $r{$field}=$list;
                    }
                    for my $field (qw(shared head)) {
                        die "bad decision\n" unless JSON::PP::is_bool($in->{$field});
                        $r{$field}=$in->{$field};
                    }
                    $r{job}=$job;
                    $r{message}=$in->{message};
                    $r{digest}=$in->{digest};
                    reject("invalid envelope\n") unless defined $r{message} && !ref($r{message}) &&
                        $r{message} !~ /\0/ && (length($r{message}) || $r{head}) &&
                        $r{digest} =~ /\A[a-f0-9]{64}\z/ && $json->encode(\%r) eq $bytes;
                }
                mkdir($op,0700) or -d $op && !-l $op or die;
                open my $owner,"<",$op or die;
                if ($action eq "group") { flock($owner,6) or reject("pending\n") }
                else { flock($owner,2) or die }
                if (-e "$op/request") {
                    reject("conflicting duplicate\n") unless bounded(regular("$op/request")) eq $bytes;
                } else {
                    my ($fh,$stage)=tempfile(".accept.XXXXXXXX",DIR=>$op,UNLINK=>1);
                    print {$fh} $bytes or die;
                    close $fh or die;
                    rename($stage,"$op/request") or die;
                }
            }
            print "$id\n";
            exit;
        }
        # The cs -commit-paths options a submitter names, the paths on stdin:
        # one reader for a worker commit and for a self commit by a coordinator.
        sub commit_options {
            my %c;
            @c{qw(paths leave dirty shared head message job)}=(paths(\*STDIN),[],[],JSON::PP::false,JSON::PP::false,"","");
            while (@_) {
                my $k=shift;
                if ($k eq "--accept-head") { $c{head}=JSON::PP::true; next }
                if ($k eq "--accept-shared") { $c{shared}=JSON::PP::true; next }
                die "missing argument\n" unless @_;
                my $v=shift;
                if ($k eq "--leave-file") { $c{leave}=paths(regular($v)); next }
                $v=decode("UTF-8",$v,FB_CROAK);
                if ($k eq "--include-dirty") { push @{$c{dirty}},$v }
                elsif ($k eq "--job") { $c{job}=$v }
                elsif ($k eq "-m") { $c{message}=$v }
                else { die "unknown option\n" }
            }
            die "incomplete commit\n" unless length($c{job}) && (length($c{message}) || $c{head});
            return %c;
        }
        if ($action eq "group") {
            my $verb=shift @args;
            my %f;
            if ($verb eq "job-new-unattended") {
                $verb="job-new";
                $f{route}="unattended";
                $f{task}=shift @args;
            }
            if ($verb eq "spawn" && !length($args[0])) {
                shift @args;
                $f{brief}="";
            } elsif ($verb eq "job-new" || $verb eq "spawn") {
                my $file=shift @args;
                open my $fh,"<",$file or die "cannot read brief\n";
                my $buf="";
                while (length($buf)<=65536) {
                    my $n=sysread $fh,$buf,65537-length($buf),length($buf);
                    die "cannot read brief\n" unless defined $n;
                    last unless $n;
                }
                die "brief exceeds 65536 bytes\n" if length($buf)>65536;
                $f{brief}=eval { decode("UTF-8",$buf,FB_CROAK) };
                die "brief is not UTF-8\n" unless defined $f{brief};
            }
            @args=map { decode("UTF-8",$_,FB_CROAK) } @args unless $verb eq "commit";
            if ($verb eq "job-new") {
                @f{qw(member mode)}=splice(@args,0,2);
                for (qw(self fenced)) {
                    $f{$_}=shift(@args) eq "yes" ? JSON::PP::true : JSON::PP::false;
                }
                $f{writes}=\@args;
            } elsif ($verb eq "spawn") {
                $f{name}=shift @args;
                $f{tasks}=\@args;
            } elsif ($verb eq "job-close") { @f{qw(id as)}=@args }
            elsif ($verb eq "job-send") { $f{id}=$args[0] }
            elsif ($verb eq "add") { @f{qw(member consent)}=@args }
            elsif ($verb eq "rm" || $verb eq "open") { $f{member}=$args[0] }
            elsif ($verb eq "msg") { @f{qw(to kind reply body)}=@args }
            elsif ($verb eq "task") { @f{qw(member body)}=@args }
            elsif ($verb eq "mark") { @f{qw(kind value)}=@args }
            elsif ($verb eq "task-archive") { @f{qw(op store)}=@args }
            elsif ($verb eq "commit") {
                # A self job commits from the head its claim records: no --accept-head.
                %f=commit_options(@args);
                die "invalid group request\n" if delete $f{head};
            }
            group_fields($verb,\%f);
        } elsif ($action eq "report") {
            die "invalid report arguments\n" unless @args==2 && length($args[1]) && length($args[1]) <= 2048;
            @r{qw(job message)}=map { decode("UTF-8",$_,FB_CROAK) } @args;
        } elsif ($action eq "recover") {
            die "invalid recovery arguments\n" unless @args==6;
            @r{qw(job verb ref oid)}=@args;
            snapshot(@r{qw(ref oid verb)});
            $r{digest}=recovery(\%r,@args[4,5]);
        } else {
        die "unsupported action\n" unless $action eq "commit";
        %r=(%r,commit_options(@args));
        $r{digest}=proof($top,$r{paths});
        }
        my $bytes=$json->encode(\%r);
        die "oversized request\n" if length($bytes)>$limit;
        my ($fh,$stage)=tempfile(".submit.XXXXXXXX",DIR=>$slot,UNLINK=>1);
        print {$fh} $bytes or die;
        close $fh or die;
        # Serialize cooperating submitters without a persistent lock file.
        open my $dir,"<",$slot or die;
        flock($dir,2) or die;
        reject("slot occupied\n") if -e $dest || -l $dest;
        rename $stage,$dest or die;
        print "queued\n";
    ' -- "$@"
}

_request_submit() { _request_codec submit "$@"; }
_request_accept() { _request_codec accept "$1" "$2" "$3" "$4" "$5" commit "$6" "$7"; }

# All mutations here run under the checkout lock. Link a complete file
# exactly once. A crash after linking can leave a harmless staging name.
_request_once() {
    local tmp rc=0
    tmp=$(cs_mktemp_in "$(_cs_path_dir "$1")" "$(_cs_path_base "$1").tmp.XXXXXX") || return 1
    printf '%s\n' "$2" > "$tmp" && ln -- "$tmp" "$1" 2>/dev/null || rc=1
    unlink "$tmp" || return 1
    return "$rc"
}

_request_sequence() {
    local n=1
    [[ "$2" =~ ^[a-zA-Z0-9_-]+$ ]] || return 1
    while [ -f "$1/$2.$n/ack" ]; do
        [ -s "$1/$2.$n/receipt" ] && [ "$(<"$1/$2.$n/ack")" = "$2.$n" ] || return 1
        n=$((n+1))
    done
    printf '%s\n' "$n"
}

_request_begin() { _request_once "$1/intent" "$2"; }

# The checkout marker is authoritative. A crash before publishing the
# journal pointer can be repaired under the same lock without running Git.
_request_bind_active() {
    local id dir
    id=$(cat "$1/request-id") && [[ "$id" =~ ^[a-zA-Z0-9_-]+\.[1-9][0-9]*$ ]] || return 1
    dir="${1%/*}/requests/$id"
    _claim_has "$dir" request || return 1
    if [ ! -e "$dir/intent" ]; then
        _request_begin "$dir" "${1##*/}" || return 1
    fi
    [ "$(<"$dir/intent")" = "${1##*/}" ]
}

_request_status() {
    [[ "$2" =~ ^[a-zA-Z0-9_-]+$ && "$3" =~ ^[1-9][0-9]*$ ]] || return 1
    jq -ce --arg id "$2.$3" 'select(.operation==$id and
        (.state=="completed" or .state=="reviewed-uncertain"))' "$1/$2.$3/receipt"
}

_request_ack() {
    [ "$(_request_sequence "$1" "$2")" = "$3" ] && [ -s "$1/$2.$3/receipt" ] &&
        _request_status "$@" >/dev/null && _request_once "$1/$2.$3/ack" "$2.$3"
}

_request_finish() {
    local result
    result=$(jq -nc --arg id "${1##*/}" --argjson rc "$2" --arg commit "$3" --arg head "$4" --arg diagnostic "${5:0:2048}" '
        {operation:$id,state:"completed",exit:$rc,head:$head,diagnostic:$diagnostic}
        + (if $commit=="-" then {} else {commit:$commit} end)') || return 1
    _request_once "$1/receipt" "$result"
}

_request_review() {
    local result
    result=$(jq -nc --arg id "${1##*/}" --arg head "$2" --arg launch "$3" --arg peer "$4" '
        {operation:$id,state:"reviewed-uncertain",head:$head,reviewer:$launch,reviewOperation:$peer}') || return 1
    _request_once "$1/receipt" "$result" || [ "$(<"$1/receipt")" = "$result" ]
}

# A legacy helper may reconcile a request too. Its protected take and
# internal operation ID identify the reviewer in that case.
_request_review_previous() {
    local previous="$1/$2" original reviewer peer
    [ -f "$previous/request-id" ] || return 0
    original=$(cat "$previous/request-id") && [[ "$original" =~ ^[a-zA-Z0-9_-]+\.[0-9]+$ ]] || return 1
    [ "$(<"$1/requests/$original/intent")" = "$2" ] || return 1
    reviewer=$(_claim_taken_field "${_commit_paths_claim:?}" launch) && [ -n "$reviewer" ] || return 1
    peer="${_request_current:-}"
    peer="${peer##*/}"
    [ -n "$peer" ] || peer=$4
    _request_review "$1/requests/$original" "$3" "$reviewer" "$peer"
}

# Called by completion replay, before active is cleared. The sealed Unit 5
# record is authoritative even when a runner dies before printing anything.
_request_project() {
    local op="$1/$2" id rc commit head previous original diag=""
    id=$2
    if [ -f "$op/request-id" ]; then
        id=$(cat "$op/request-id") && [[ "$id" =~ ^[a-zA-Z0-9_-]+\.[0-9]+$ ]] &&
            [ "$(<"$1/requests/$id/intent")" = "$2" ] || return 1
        read -r rc commit head < "$op/result" || return 1
        if [ -f "$1/requests/$id/err" ]; then diag=$(head -c 2048 "$1/requests/$id/err"); fi
        _request_finish "$1/requests/$id" "$rc" "$commit" "$head" "$diag" ||
            _request_status "$1/requests" "${id%.*}" "${id##*.}" >/dev/null || return 1
    fi
    if [ -f "$op/reviewer" ]; then
        previous=$(sed -n 's/^reviewed: //p' "$op/intent") && [[ "$previous" =~ ^[0-9a-f]{32}$ ]] &&
            original=$(cat "$1/$previous/request-id") && [[ "$original" =~ ^[a-zA-Z0-9_-]+\.[0-9]+$ ]] &&
            _request_review "$1/requests/$original" "$(sed -n 2p "$op/intent")" "$(<"$op/reviewer")" "$id" || return 1
    fi
}

# Read the protected descriptor before main performs startup maintenance.
# The worker has no authority to allocate a sequence or acknowledge results.
_request_error() {
    printf '%s: %s\n' "$1" "$2" >&2
    return 1
}

_request_cli() {
    local dir="${CS_FENCE_CLAIM%/claim}" ref launch seq journal slot top
    ref=$(_claim_ref_of "$dir") && [ "$ref" != "${ref#*/fenced/}" ] &&
        top=$(_claim_checkout "$dir") && [ "$top" = "${CS_FENCE_TOP:-}" ] &&
        [ "$(_claim_generation "$dir")" = "${CS_FENCE_GENERATION:-}" ] &&
        [ "$(_claim_taken_field "$dir" generation)" = "$CS_FENCE_GENERATION" ] &&
        [ "$(_claim_taken_field "$dir" session)" = "${CLAUDE_SESSION_NAME:-}" ] &&
        launch=$(_claim_taken_field "$dir" launch) && [ -n "$launch" ] ||
        { _request_error "$1" "invalid or stale take in $dir"; return 1; }
    journal="$SESSIONS_ROOT/.checkouts/.operations/${ref%%/*}/requests"
    seq=$(_request_sequence "$journal" "$launch") || { _request_error "$launch" "invalid journal sequence"; return 1; }
    local id="$launch.$seq"
    [ -n "${CLAUDE_SESSION_DIR:-}" ] || { _request_error "$id" "missing session directory"; return 1; }
    slot="$CLAUDE_SESSION_DIR/.cs/local/job/requests"
    case "$1" in
        -commit-paths) shift; _request_submit "$slot" "$top" "$launch" "$CS_FENCE_GENERATION" "$seq" commit "$@" ;;
        -msg)
            local group job
            if [ "$#" = 1 ]; then
                _request_error -msg "read this session's mail with cs -msg log; it stays unread while the job runs"
                return 1
            fi
            IFS=$'\037' read -r group job <<< "$(_claim_names "$dir/claim")"
            if [ "$#" != 5 ] || [ -z "$group" ] || [ "$2" != "$group" ] ||
                { [ "$3" != -k ] && [ "$3" != --kind ]; } || [ "$4" != result ] ||
                ! perl -MEncode=decode,FB_CROAK -e 'exit 1 unless length($ARGV[0]) && length($ARGV[0]) <= 2048; decode("UTF-8",$ARGV[0],FB_CROAK)' -- "$5" 2>/dev/null; then
                _request_error -msg "use cs -msg $group -k result \"<text>\" (1 to 2048 bytes)"
                return 1
            fi
            _request_submit "$slot" "$top" "$launch" "$CS_FENCE_GENERATION" "$seq" report "$group/$job" "$5" ;;
        -recover)
            [ "$#" = 4 ] || { _request_error "$id" "recovery needs action, ref and object ID"; return 1; }
            local group job
            IFS=$'\037' read -r group job <<< "$(_claim_names "$dir/claim")"
            _request_submit "$slot" "$top" "$launch" "$CS_FENCE_GENERATION" "$seq" recover "$group/$job" "$2" "$3" "$4" "$dir" "$CLAUDE_SESSION_DIR" ;;
        -request-ack)
            [ "$#" = 2 ] && [ "${2:-}" = "$id" ] ||
                { _request_error "$id" "acknowledgement does not match ${2:-missing ID}"; return 1; }
            [ -f "$journal/$id/receipt" ] || { _request_error "$id" "no receipt to acknowledge"; return 1; }
            _request_codec ack "$slot" "$top" "$launch" "$CS_FENCE_GENERATION" "$seq" ack "$journal" ;;
        -request-resume)
            [ -f "$slot/$launch.$seq" ] || [ -f "$journal/$launch.$seq/request" ] ||
                { _request_error "$id" "no request to resume"; return 1; }
            _request_codec resume "$slot" "$top" "$launch" "$CS_FENCE_GENERATION" "$seq" resume ;;
        -request-status)
            if [ -f "$journal/$launch.$seq/receipt" ]; then
                _request_status "$journal" "$launch" "$seq" || { _request_error "$id" "invalid receipt"; return 1; }
            elif [ -f "$journal/$launch.$seq/intent" ] && [ -f "$journal/$launch.$seq/plan" ]; then
                _request_codec progress "$slot" "$top" "$launch" "$CS_FENCE_GENERATION" "$seq" recover "$journal/$launch.$seq"
            elif [ -f "$journal/$launch.$seq/request" ]; then echo pending
            elif [ -f "$slot/$launch.$seq" ]; then echo submitted
            elif [ -d "$journal/$id" ]; then _request_error "$id" "incomplete acceptance, missing request"; return 1
            else echo idle; fi ;;
        *) _request_error "$id" "unknown action $1"; return 1 ;;
    esac || {
        [ "$?" != 1 ] || return 1
        _request_error "$id" "request action failed"
    }
}

# Receipt lookup after claim retirement needs no checkout, lock or startup.
_request_lookup() {
    local journal found="" root="$SESSIONS_ROOT/.checkouts/.operations" receipt
    [[ "$1" =~ ^[a-zA-Z0-9_-]+\.[1-9][0-9]*$ ]] ||
        { _request_error "cs -request-status" "${1//[[:cntrl:]]/?} is not an operation id"; return 1; }
    for journal in "$root"/*/requests "$SESSIONS_ROOT/.groups/requests"/*; do
        [ -e "$journal/$1/receipt" ] || [ -L "$journal/$1/receipt" ] || continue
        [ -z "$found" ] ||
            { _request_error "cs -request-status" "multiple receipts for $1"; return 1; }
        _claim_listable "$journal" && _claim_listable "$journal/$1" && _claim_has "$journal/$1" receipt ||
            { _request_error "cs -request-status" "cannot verify receipt for $1"; return 1; }
        found="$journal"
    done
    [ -n "$found" ] || { _request_error "cs -request-status" "no receipt for $1 yet"; return 1; }
    receipt=$(_request_status "$found" "${1%.*}" "${1##*.}" 2>/dev/null) ||
        { _request_error "cs -request-status" "cannot read receipt for $1"; return 1; }
    printf '%s\n' "$receipt"
}

# A missing delivery copy is never authority to run the helper again.
_request_rebuild() {
    local internal op
    internal=$(cat "$2/intent") && [[ "$internal" =~ ^[0-9a-f]{32}$ ]] || return 1
    op="$1/$internal"
    _claim_has "$op" completion && _claim_has "$op" request-id &&
        [ "$(<"$op/request-id")" = "${2##*/}" ] &&
        _claim_completion_record "$op" | cmp -s - "$op/completion" &&
        _request_project "$1" "$internal"
}

# Resolve the same launch on both sides of the lock wait. A close,
# replaced repository or superseded callback must invalidate the waiter.
_request_authority() {
    _request_top=$(sed -n 's/^path: //p' "$_request_claim/claim") &&
        [ "$(_claim_identity "$_request_top")" = "$key" ] &&
        [ -d "$_request_top/.git" ] && [ ! -L "$_request_top/.git" ] &&
        grep -Fxq "git-id: $(_claim_identity "$_request_top/.git")" "$_request_claim/claim" || return 1
    if [ -n "${CS_REQUEST_NONCE:-}" ]; then
        [ "$(<"$_request_claim/fence.launch")" = "$CS_REQUEST_NONCE" ] &&
            [ "$(<"$_request_claim/fence.ready")" = "$CS_REQUEST_NONCE" ] || return 1
    fi
    IFS=$'\037' read -r group job <<< "$(_claim_names "$_request_claim/claim")"
    [ "$ref" = "$key/fenced/$group@$job" ] &&
        [ "$(_claim_taken_field "$_request_claim" session)" = "$member" ] &&
        [ "$(_claim_taken_field "$_request_claim" launch)" = "$launch" ] &&
        [ "$(_claim_taken_field "$_request_claim" generation)" = "$gen" ] &&
        [ "$(_claim_generation "$_request_claim")" = "$gen" ] &&
        _job_record "$SESSIONS_ROOT/$group" "$job" && [ "$_JOB_MEMBER" = "$member" ] &&
        [ "$_JOB_FENCED" = yes ] && ! _job_closed "$SESSIONS_ROOT/$group/.cs/local/jobs/$job" || return 1
    folder=$(cd -P -- "$SESSIONS_ROOT/$member" && pwd -P) || return 1
    slot="$folder/.cs/local/job/requests"
    while [ "$folder" != "$_request_top" ]; do
        [ -n "$folder" ] && [ ! -e "$folder/.git" ] && [ ! -L "$folder/.git" ] || return 1
        folder=${folder%/*}
    done
}

_request_untouched() {
    local marker
    _claim_listable "$1" || return 1
    for marker in "$1"/applying.* "$1"/applied.* "$1"/staging.*; do
        [ ! -e "$marker" ] && [ ! -L "$marker" ] || return 1
    done
}

_request_owns_restore() {  # request directory, claim directory
    local op="$1" claim="$2" launch gen job
    _claim_has "$op" request && _claim_has "$op" plan &&
        launch=$(_claim_taken_field "$claim" launch) && [ -n "$launch" ] &&
        gen=$(_claim_generation "$claim") && [ "$(_claim_taken_field "$claim" generation)" = "$gen" ] || return 1
    job=${claim##*/}
    jq -e --arg job "${job/@//}" --arg gen "$gen" --arg launch "$launch" --arg id "${op##*/}" '
        .action=="recover" and .verb=="restore" and .generation==$gen and .job==$job and
        .launch==$launch and (.launch+"."+(.sequence|tostring))==$id' "$op/request" >/dev/null
}

_request_reviewable_restore() {
    local op="$1" oid
    _claim_listable "$op" && _claim_has "$op" intent && _claim_has "$op" plan &&
        _claim_has "$op" request && [ ! -e "$op/recovered" ] && [ ! -L "$op/recovered" ] &&
        _request_batches "$op" >/dev/null &&
        { _claim_has "$op" applying.0 || _claim_has "$op" applied.0 ||
            { _claim_has "$op" staging.0 && tail -1 "$op/staging.0" | grep -Eq "^[0-9]+ (directory|file)$"; }; } &&
        oid=$(jq -er 'select(.action=="recover" and .verb=="restore") | .oid' "$op/request") &&
        [ "$(<"$op/intent")" = "$oid" ]
}

_request_restore_advice() {
    local job
    _request_reviewable_restore "$1" || return 0
    job=$(jq -er .job "$1/request") || return 1
    printf 'Review HEAD and the files listed by cs -request-status in the owning session before running\ncs -commit-paths --job %s --accept-head\n' "$job" >&2
}

# Reconstruct authority from the protected request and the still-live take.
# A peer may trigger settlement, but supplies neither the paths nor the ref.
_request_settle_intent() {
    local store="$1" op="$2" id="${2##*/}" key="${1##*/}" claim job top member folder
    local oid head shadow verb current
    job=$(jq -er '.job' "$op/request") && claim=$(_claim_dir "$key/fenced/${job/\//@}") &&
        top=$(_claim_checkout "$claim") && member=$(_claim_taken_field "$claim" session) &&
        [ -n "$member" ] && [ -d "$top/.git" ] && [ ! -L "$top/.git" ] &&
        cmp -s "$op/grants.descriptor" "$claim/claim" &&
        grep -Fxq "git-id: $(_claim_identity "$top/.git")" "$claim/claim" &&
        [ "$(_claim_taken_field "$claim" launch)" = "${id%.*}" ] &&
        [ "$(_claim_taken_field "$claim" generation)" = "$(jq -er .generation "$op/request")" ] &&
        oid=$(jq -er --arg id "$id" 'select(.action=="recover" and (.launch+"."+(.sequence|tostring))==$id) | .oid' "$op/request") &&
        [ "$(<"$op/intent")" = "$oid" ] && verb=$(jq -er .verb "$op/request") &&
        shadow=$(jq -er .ref "$op/request") || return 1
    if _claim_has "$op" recovery-head; then
        head=$(cat "$op/recovery-head") || return 1
    elif [ "$verb" = discard ]; then
        head=$(cat "$op/discard-head") || return 1
    else
        head=$(_claim_line_fact "${claim%/*}" head) || return 1
    fi
    [ -n "$head" ] || return 1
    if [ "$verb" = restore ]; then
        folder=$(cd -P -- "$SESSIONS_ROOT/$member" && pwd -P) || return 1
        local transport="$folder/.cs/local/job/requests"
        _request_check_stages "$op" "$top" "$transport" cleanup || return 1
        if _request_untouched "$op"; then return 0; fi
        # Leave incomplete or changed plans for the marker-gated close
        # and manual review paths. Never replay a file write here.
        _request_check_stages "$op" "$top" "$transport" verify || return 0
    else
        [ "$verb" = discard ] && _request_untouched "$op" || return 1
    fi
    current=$(git --git-dir="$top/.git" for-each-ref --format='%(objectname)' "$shadow" 9>&-) || return 1
    if [ "$current" = "$oid" ]; then
        if [ "$verb" = discard ]; then
            _request_finish "$op" 1 - "$head" "discard interrupted before ref deletion" || return 1
            return 0
        fi
        git --git-dir="$top/.git" --work-tree="$top" update-ref -d "$shadow" "$oid" 9>&- || return 1
    fi
    _request_once "$op/recovered" "$oid $head"
}

_request_replay_recovery() {
    local store="$1" id op oid head
    id=$(cat "$store/recovering") && [[ "$id" =~ ^[a-zA-Z0-9_-]+\.[1-9][0-9]*$ ]] || return 1
    op="$store/requests/$id"
    # A sealed effect can bypass cleanup and verification on replay.
    if _claim_has "$op" intent && { _claim_has "$op" recovered || _claim_has "$op" receipt; }; then
        case "$(jq -er .verb "$op/request")" in
            restore) _request_batches "$op" >/dev/null || return 1 ;;
            discard) ;;
            *) return 1 ;;
        esac
    fi
    if _claim_has "$op" receipt && _request_reviewable_restore "$op" &&
        _request_status "$store/requests" "${id%.*}" "${id##*.}" |
            jq -e '.state=="reviewed-uncertain" and .head and .applied and .unverified and .remaining' >/dev/null; then
        unlink "$store/recovering"
        return
    fi
    if _claim_has "$op" intent && _claim_has "$op" plan && _claim_has "$op" request &&
        [ ! -e "$op/recovered" ] && [ ! -e "$op/receipt" ]; then
        _request_settle_intent "$store" "$op" || return 1
    fi
    # A refusal can be durable before the runner releases the checkout.
    if [ -f "$op/receipt" ] && _request_untouched "$op" &&
        _request_status "$store/requests" "${id%.*}" "${id##*.}" | jq -e '.state=="completed" and .exit==1' >/dev/null; then
        unlink "$store/recovering"
        return
    fi
    if [ -n "${2:-}" ] && [ ! -e "$op/recovered" ] && [ ! -e "$op/receipt" ] &&
        _request_untouched "$op" && _request_owns_restore "$op" "$3"; then
        head=$(_claim_line_fact "${3%/*}" head) &&
            _request_finish "$op" 1 - "$head" "restore cancelled before application: job $2" &&
            unlink "$store/recovering"
        return
    fi
    # The reservation precedes intent. No application or ref deletion
    # can start before intent exists. Restage and recheck on the next run.
    if [ ! -e "$op/intent" ] && [ ! -L "$op/intent" ] &&
        _claim_has "$op" plan && _claim_has "$op" request &&
        [ ! -e "$op/recovered" ] && [ ! -e "$op/receipt" ] &&
        _request_untouched "$op"; then
        unlink "$store/recovering"
        return
    fi
    # Only the owning launch may restart a recovery with no file effects.
    if [ "$op" = "${_request_current:-}" ] && [ ! -e "$op/recovered" ] &&
        _claim_has "$op" intent && _claim_has "$op" plan && _claim_has "$op" request &&
        _request_untouched "$op" && [ ! -e "$op/receipt" ]; then
        unlink "$op/intent" && unlink "$store/recovering"
        return
    fi
    _claim_has "$op" recovered && _claim_has "$op" request && _claim_has "$op" intent &&
        read -r oid head < "$op/recovered" && [ -n "$head" ] &&
        [ "$(<"$op/intent")" = "$oid" ] &&
        jq -e --arg oid "$oid" --arg id "$id" '.action=="recover" and .oid==$oid and
            (.launch+"."+(.sequence|tostring))==$id' "$op/request" >/dev/null || return 1
    if [ ! -e "$op/receipt" ]; then
        local diagnostic=""
        if _claim_has "$op" encoding; then
            diagnostic=$(head -c 2048 "$op/encoding") || return 1
        fi
        _request_finish "$op" 0 - "$head" "$diagnostic" || return 1
        if [ -n "$diagnostic" ]; then printf '%s\n' "$diagnostic" >&2; fi
    fi
    _request_status "$store/requests" "${id%.*}" "${id##*.}" |
        jq -e --arg head "$head" '.exit==0 and .head==$head' >/dev/null &&
        unlink "$store/recovering"
}

_request_run() (
    local member="${1:-}" launch="${CS_REQUEST_LAUNCH:-}" gen="${CS_FENCE_GENERATION:-}"
    [ -n "$member" ] && [ -n "$launch" ] && [ -n "$gen" ] && [ -n "${CS_FENCE_CLAIM:-}" ] ||
        { _request_error "${launch:-commit-requests}" "missing member, launch, generation or claim"; exit 1; }
    local _request_claim="${CS_FENCE_CLAIM%/claim}" _request_top _request_current _request_lock
    local ref key group job folder slot journal store seq id="$launch" active arg rc=0 head
    local -a opts=()
    _request_abort() { _request_error "$id" "$1"; exit 1; }
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
    ref=$(_claim_ref_of "$_request_claim") && [ "$ref" != "${ref#*/fenced/}" ] || _request_abort "invalid claim reference"
    key=${ref%%/*}
    _request_authority || _request_abort "stale or invalid take"
    store=$(_claim_operation_store "$key") || _request_abort "cannot resolve operation store"
    case "$store/" in "$_request_top/"*) _request_abort "operation store inside checkout" ;; esac
    journal="$store/requests"
    [ -d "$journal" ] || mkdir -m 700 "$journal" 2>/dev/null || [ -d "$journal" ] || _request_abort "cannot create journal"
    _claim_listable "$journal" && seq=$(_request_sequence "$journal" "$launch") || _request_abort "invalid journal sequence"
    id="$launch.$seq"
    _request_current="$journal/$id"
    # A kill after publishing ack can leave transport names behind.
    if [ "$seq" -gt 1 ]; then
        _request_codec retire "$slot" "$_request_top" "$launch" "$gen" "$((seq-1))" ack || _request_abort "cannot retire acknowledged slot"
    fi
    # Freeze worker bytes before contention. Status remains read-only.
    if [ "${2:-run}" != ack ] && [ ! -e "$slot/$id.ack" ]; then
        if [ -e "$slot/$id" ] || [ -L "$slot/$id" ]; then
            _request_accept "$slot" "$_request_top" "$launch" "$gen" "$seq" "$journal" "$group/$job" >/dev/null || _request_abort "request acceptance failed"
        elif [ ! -f "$_request_current/request" ]; then
            [ ! -d "$_request_current" ] || _request_abort "incomplete acceptance, missing request"
            exit 0
        fi
    fi
    _request_lock="$_request_top/.git/cs-commit-paths.lock"
    _cs_lock "$_request_lock" 30 || { echo pending >&2; exit 1; }
    _request_authority && [ "$_request_lock" = "$_request_top/.git/cs-commit-paths.lock" ] || _request_abort "take changed during lock wait"
    local current
    current=$(_request_sequence "$journal" "$launch") || _request_abort "invalid journal sequence"
    [ "$seq" = "$current" ] || exit 0
    local action=""
    if [ -f "$_request_current/request" ]; then
        action=$(jq -er .action "$_request_current/request") || _request_abort "invalid request"
    fi
    if [ "$action" != report ] && [ -f "$store/recovering" ]; then
        _request_replay_recovery "$store" || {
            [ "$(<"$store/recovering")" = "$id" ] || _request_abort "blocked by recovery $(cat "$store/recovering")"
        }
    fi
    case "${2:-run}" in
        ack) _request_ack "$journal" "$launch" "${3:-}" &&
            _request_codec retire "$slot" "$_request_top" "$launch" "$gen" "$seq" ack || _request_abort "invalid acknowledgement or slot cleanup failed"
            exit 0 ;;
        run|resume) ;;
        *) _request_abort "unsupported runner action" ;;
    esac
    if [ -e "$slot/$id.ack" ] || [ -L "$slot/$id.ack" ]; then
        _request_codec check-ack "$slot" "$_request_top" "$launch" "$gen" "$seq" ack "$journal" &&
            _request_ack "$journal" "$launch" "$seq" &&
            _request_codec retire "$slot" "$_request_top" "$launch" "$gen" "$seq" ack || _request_abort "invalid acknowledgement or slot cleanup failed"
        exit 0
    fi
    active=""
    if [ "$action" != report ]; then
        active=$(_claim_active_operation "$key") || _request_abort "invalid active operation"
    fi
    if [ -n "$active" ] && [ -f "$active/request-id" ]; then
        _request_bind_active "$active" || _request_abort "cannot bind active operation"
    fi
    if [ -n "$active" ] && [ -f "$active/completion" ] && [ ! -f "$active/unresolved" ]; then
        _claim_resume_operation "$key" "" "" "" "" "$_request_claim"
    fi
    if [ -f "$_request_current/intent" ] && [ ! -e "$_request_current/receipt" ]; then
        _request_rebuild "$store" "$_request_current" || :
    fi
    if [ -f "$_request_current/receipt" ]; then
        _request_status "$journal" "$launch" "$seq" || _request_abort "invalid receipt"
        exit
    fi
    if [ -e "$_request_current/intent" ]; then
        if [ -f "$_request_current/plan" ]; then
            _request_codec progress "$slot" "$_request_top" "$launch" "$gen" "$seq" recover "$_request_current" >&2
            if jq -e '.verb=="discard"' "$_request_current/request" >/dev/null; then
                _request_abort "cannot settle interrupted discard from its snapshot ref"
            fi
            _request_restore_advice "$_request_current"
        fi
        echo "uncertain operation $id requires review" >&2
        exit 1
    fi
    printf '%s\0' "${_JOB_WRITES[@]}" > "$_request_current/grants" &&
        _claim_matches_take "$_request_claim" "$gen" "$group" "$job" "$member" "$_request_top" "$_request_current/grants" || _request_abort "claim or grants changed"
    if [ "$action" = report ]; then
        local text err
        IFS= read -r -d '' text < <(jq -j '.message, "\u0000"' "$_request_current/request") || _request_abort "invalid report"
        head=$(head -1 "${_request_claim%/*}/head") || head=-
        # Delivery cannot be reconstructed from a mailbox the recipient may drain.
        _request_begin "$_request_current" report || _request_abort "cannot record report intent"
        # _mail_send refuses through error(), status 1, only before it writes
        # the mail, so that refusal delivered nothing and its receipt says so.
        # Any other status may come after the delivery.
        err=$( (CLAUDE_SESSION_NAME="$member" CLAUDE_SESSION_META_DIR="" _MAIL_JOB_ID="$job" \
            _mail_send "$group" -k result "$text") 2>&1 >/dev/null ) || rc=$?
        case "$rc" in
            0) err="" ;;
            1) ;;
            *) _request_abort "report delivery failed" ;;
        esac
        _request_finish "$_request_current" "$rc" - "$head" "$err" || _request_abort "cannot publish receipt"
    elif [ "$action" = recover ]; then
        [ -z "$(_claim_active_operation "$key")" ] || _request_abort "active operation prevents recovery"
        _request_restore "$SESSIONS_ROOT/$member" 2>"$_request_current/err" || rc=1
    elif _request_codec prepare "$slot" "$_request_top" "$launch" "$gen" "$seq" commit "$_request_current" 2>"$_request_current/err"; then
        while IFS= read -r -d '' arg; do opts+=("$arg"); done < "$_request_current/opts"
        run_commit_paths "${opts[@]}" < "$_request_current/paths" > "$_request_current/out" 2> "$_request_current/err" || rc=$?
    else
        rc=1
    fi
    if [ -f "$_request_current/recovered" ]; then
        _request_replay_recovery "$store" || _request_abort "cannot replay recovery"
    fi
    if [ ! -f "$_request_current/receipt" ]; then
        if { [ -e "$_request_current/intent" ] && [ ! -f "$_request_current/recovered" ]; } || [ "$rc" -gt 5 ]; then
            cat "$_request_current/err" >&2
            if [ -f "$_request_current/plan" ] && _request_untouched "$_request_current"; then
                _request_abort "recovery interrupted before completion, resume this request"
            fi
            _request_restore_advice "$_request_current"
            _request_abort "operation incomplete, review required"
        fi
        head=$(head -1 "${_request_claim%/*}/head") || head=-
        _request_finish "$_request_current" "$rc" - "$head" "$(head -c 2048 "$_request_current/err")" || _request_abort "cannot publish receipt"
    fi
    _request_status "$journal" "$launch" "$seq" || _request_abort "invalid receipt"
)

# Count the generated grants, including shared missing ancestors only once.
# Freeze the ranges before intent because those ancestors can exist on replay.
_request_profiles() {
    local top="$1" op="$2" id="$3" count="$4" first=0 last suffix="" profile grants
    : > "$op/batches" || return 1
    while [ "$first" -lt "$count" ]; do
        last=$((first+511))
        [ "$last" -lt "$count" ] || last=$((count-1))
        profile="$op/restore$suffix.sb"
        while :; do
            _fence_commit_profile "$top" "$op" restore "$id" "$first" "$last" > "$profile" || return 1
            grants=$(grep -c '(literal ' "$profile") || return 1
            [ "$grants" -gt 6666 ] || break
            [ "$first" -lt "$last" ] || return 1
            last=$(((first+last)/2))
        done
        if ! sandbox-exec -f "$profile" /usr/bin/true 9>&-; then
            echo "restore profile failed for files $first-$last of $count ($(wc -c < "$profile") bytes, $grants literal grants)" >&2
            return 1
        fi
        printf '%s %s\n' "$first" "$last" >> "$op/batches" || return 1
        first=$((last+1))
        suffix=".$first"
    done
}

# Validate the complete partition before any batch can change the checkout.
_request_batches() {
    local count
    count=$(jq -er 'arrays | length | select(.>0)' "$1/plan") || return 1
    perl -MFcntl=:DEFAULT -e '
        my ($op,$count)=@ARGV;
        my $fh;
        sysopen($fh,"$op/batches",O_RDONLY|O_NOFOLLOW|O_NONBLOCK) && -f $fh
            or die "missing restore batches\n";
        my $next=0;
        my $ranges="";
        while (my $line=<$fh>) {
            $line =~ /\A(0|[1-9]\d{0,5}) (0|[1-9]\d{0,5})\n\z/ &&
                $1==$next && $2>=$next && $2<$count && $2-$next<512
                or die "invalid restore batches\n";
            $next=$2+1;
            $ranges.=$line;
        }
        close $fh && $next==$count or die "incomplete restore batches\n";
        print $ranges;
    ' -- "$1" "$count"
}

_request_check_stages() {
    local op="$1" top="$2" slot="$3" mode="$4" id="${1##*/}"
    local first last ranges
    ranges=$(_request_batches "$op") || return 1
    if [ "$mode" = cleanup ]; then
        local -a markers=("$op"/staging.*)
        [ -e "${markers[0]:-}" ] || return 0
    fi
    while read -r first last; do
        [ "$first" != 0 ] || first=""
        _request_codec "$mode" "$slot" "$top" "${id%.*}" - "${id##*.}" recover "$op" "$first" "$last" || return 1
    done <<< "$ranges"
}

_request_restore() {
    local op="$_request_current" shadow oid verb recorded_head
    recorded_head=$(head -1 "${_request_claim%/*}/head") || return 1
    shadow=$(jq -er .ref "$op/request") && oid=$(jq -er .oid "$op/request") &&
        verb=$(jq -er .verb "$op/request") || return 1
    [ ! -e "$store/recovering" ] || return 1
    _request_codec stage "$slot" "$_request_top" "$launch" "$gen" "$seq" recover "$op" "$_request_claim" "$1" 9>&- ||
        return 1
    local count first last ranges status
    if [ "$verb" = restore ]; then
        count=$(jq -er length "$op/plan") && [ "$count" -gt 0 ] &&
            _request_profiles "$_request_top" "$op" "$id" "$count" || return 1
    fi
    printf '%s\n' "$recorded_head" > "$op/recovery-head" || return 1
    _request_once "$store/recovering" "$id" && _request_begin "$op" "$oid" || return 1
    if [ "$verb" = restore ]; then
        ranges=$(_request_batches "$op") || return 1
        while read -r first last; do
            [ "$first" != 0 ] || first=""
            status=0
            _request_codec apply "$slot" "$_request_top" "$launch" "$gen" "$seq" recover "$op" "$first" "$last" || status=$?
            if [ "$status" != 0 ]; then
                _request_check_stages "$op" "$_request_top" "$slot" cleanup || return 1
                { [ "$status" -lt 128 ] || [ "$status" -eq 255 ]; } && _request_untouched "$op" || return 1
                _request_finish "$op" 1 - "$recorded_head" "$(head -c 2048 "$op/err")" &&
                    _request_replay_recovery "$store"
                return
            fi
            _claim_has "$op" "applied.$last" || return 1
        done <<< "$ranges"
    fi
    git --git-dir="$_request_top/.git" --work-tree="$_request_top" update-ref -d "$shadow" "$oid" 9>&- &&
        _request_once "$op/recovered" "$oid $recorded_head"
}

_group_launch_matches() {
    local file="$SESSIONS_ROOT/.groups/launch/$1/launch"
    [[ "$2" =~ ^[0-9a-f]{32}$ ]] && [ -f "$file" ] && [ ! -L "$file" ] &&
        printf '%s\n' "$2" | cmp -s - "$file"
}

_group_request_lock() {
    _claim_listable "$1" && exec 8< "$1" || return 1
    perl -e 'open my $d,"<&=8" or die; flock($d,6) or exit 1' ||
        { echo pending >&2; return 1; }
}

_group_uncertain() {
    echo "uncertain operation $1 requires review; type: !cs -group reconcile $1" >&2
    return 1
}

# Serialize the scan and first intent across launches. Never wait for another
# operation. Closing the subshell drops the journal lock before any verb runs.
_group_request_intent() (
    local other
    exec 7< "$journal" || exit 1
    perl -e 'open my $d,"<&=7" or die; flock($d,6) or exit 1' || { echo pending >&2; exit 1; }
    for other in "$journal"/*; do
        [ "$other" != "$dir" ] && [ -f "$other/intent" ] && [ ! -e "$other/receipt" ] || continue
        _group_request_lock "$other" || exit 1
        [ -e "$other/receipt" ] || { _group_uncertain "${other##*/}"; exit 1; }
    done
    [ -f "$dir/intent" ] || _request_begin "$dir" "$intent"
)

_group_request_finish() {
    local result
    result=$(jq -cn --arg id "${1##*/}" --argjson rc "$2" --arg job "$3" --arg head "${4:--}" \
        --rawfile out <(head -c 8192 "$1/out") --rawfile err <(head -c 2048 "$1/err") '
        {operation:$id,state:"completed",exit:$rc,head:$head,diagnostic:$err,output:$out}
        + (if $job=="" then {} else {job:$job} end)') || return 1
    _request_once "$1/receipt" "$result"
}

# Only the trusted verb subprocess records effects. A partial write must
# leave the operation for review rather than authorize another attempt.
_group_step() {
    [ -n "${_GROUP_STEPS:-}" ] || return 0
    printf '%s %s%s\n' "$1" "$2" "${3:+ $3}" >> "$_GROUP_STEPS" ||
        error "cannot record $1 $2 in $_GROUP_STEPS"
}

# Publish the diagnostic before the failure marker so replay can use it
# even if the runner stops before writing the receipt.
_group_tmux_failure() {
    [ -n "${_GROUP_STEPS:-}" ] || error "$2"
    printf "${RED}Error: %s${NC}\n" "$2" >&2 || exit 1
    [ "$3" -lt 128 ] || exit "$3"
    _group_step failed "$1"
    exit 1
}

# Each of these verbs performs one recorded effect. A begun line by
# itself, or a torn completion, cannot authorize a receipt or a retry.
_group_step_complete() {
    local record="$2" detail="${2##* }"
    case "$1:$record" in
        job-send:$'begun mail\ndone mail '"$detail")
            [[ "$detail" =~ ^[0-9]+-[0-9]+-[0-9]+$ ]] ;;
        open:$'begun pane\ndone pane'|open:$'begun pane\nfailed pane') return 0 ;;
        job-send:$'begun window\nfailed window'|spawn:$'begun window\nfailed window') return 0 ;;
        job-send:$'begun window\ndone window '"$detail"|spawn:$'begun window\ndone window '"$detail")
            [ -n "$detail" ] ;;
        task:*) _group_task_steps_complete "$record" ;;
        *) return 1 ;;
    esac
}

_group_request_execute() (
    exec 8<&-
    local _GROUP_STEPS="$dir/steps"
    local member
    case "$verb" in
        job-new)
            local -a argv=()
            local arg
            if [ -n "$replay" ] && [ -d "$jobdir" ]; then
                printf '%s\n' "$job"
                exit 0
            fi
            jq -j '.fields | ("--member",.member,
                (if .route=="unattended" then "--unattended","--task",.task else "--mode",.mode end),
                (.writes[] | "--write",.), (if .self then "--self" else empty end),
                (if .fenced then "--fenced" else empty end)) | ., "\u0000"' "$dir/request" > "$dir/args" || exit 1
            while IFS= read -r -d '' arg; do argv+=("$arg"); done < "$dir/args"
            _GROUP_GIVEN_JOB="$job" run_group job-new "${argv[@]}" --brief "$dir/brief.md" ;;
        spawn)
            local name task
            local -a spawn_args=()
            name=$(jq -er .fields.name "$dir/request") || exit 1
            cs_split_worktree_name "$name" || validate_session_name "$name"
            spawn_args=("$name")
            jq -j '.fields.tasks[] | ., "\u0000"' "$dir/request" > "$dir/args" || exit 1
            while IFS= read -r -d '' task; do spawn_args+=(--task "$task"); done < "$dir/args"
            jq -j .fields.brief "$dir/request" > "$dir/brief.md" || exit 1
            [ ! -s "$dir/brief.md" ] || spawn_args+=(--brief "$dir/brief.md")
            if [ -n "$replay" ]; then _spawn_take_back_seed "$name" "$intent" || exit 1; fi
            _SPAWN_GIVEN_TOKEN="$intent" run_spawn "${spawn_args[@]}" ;;
        job-send) run_group job-send "$job" ;;
        job-close)
            local outcome claims_rc=0
            if [ -n "$replay" ] && _job_id_ok "$job" && _job_closed "$top/.cs/local/jobs/$job"; then
                _claim_naming_job "$group" "$job" >/dev/null || claims_rc=$?
                [ "$claims_rc" != 1 ] || exit 0
            fi
            outcome=$(jq -er .fields.as "$dir/request") || exit 1
            run_group job-close "$job" --as "$outcome" ;;
        open)
            member=$(jq -er .fields.member "$dir/request") || exit 1
            run_group open "$member" ;;
        list) run_group list --porcelain ;;
        commit)
            # A self job's commit, checked here against the job record and
            # its claim, then made from the member's checkout as the group.
            local spec self_id claim checkout arg head commit_rc=0
            local -a argv=()
            spec=$(jq -er .fields.job "$dir/request") || exit 1
            self_id=${spec#*/}
            spec=${spec//[[:cntrl:]]/?}
            [ "${spec%%/*}" = "$group" ] && [ "$self_id" != "$spec" ] && _job_id_ok "$self_id" ||
                error "job $spec is not a job of $group; nothing committed"
            _job_record "$SESSIONS_ROOT/$group" "$self_id" || error "group $group has no job $self_id; nothing committed"
            [ "$_JOB_SELF" = yes ] || error "job $spec is not a self job; nothing committed"
            ! _job_closed "$SESSIONS_ROOT/$group/.cs/local/jobs/$self_id" || error "job $spec is closed; nothing committed"
            claim=$(_claim_naming_job "$group" "$self_id") && [ "$claim" = "${claim%$'\n'*}" ] &&
                [ "$(_claim_taken_field "$claim" route)" = self ] &&
                [ "$(_claim_taken_field "$claim" session)" = "$group" ] ||
                error "job $spec is not taken by $group on the self route; nothing committed"
            checkout=$(_claim_checkout "$claim") && cd -- "$checkout" ||
                error "cannot identify the checkout of job $spec; nothing committed"
            jq -j '.fields.paths[] | ., "\u0000"' "$dir/request" > "$dir/paths" &&
                jq -j '.fields.leave[] | ., "\u0000"' "$dir/request" > "$dir/leave" &&
                jq -j --arg job "$group/$self_id" --arg leave "$dir/leave" '.fields |
                    ("--job",$job,"-m",.message,"--leave-file",$leave,
                    (if .shared then "--accept-shared" else empty end), (.dirty[] | "--include-dirty",.)) |
                    ., "\u0000"' "$dir/request" > "$dir/args" || exit 1
            while IFS= read -r -d '' arg; do argv+=("$arg"); done < "$dir/args"
            # run_commit_paths runs git under the committer profile for
            # this claim, and takes the checkout's commit lock itself.
            local _commit_paths_self_claim="$claim"
            run_commit_paths "${argv[@]}" < "$dir/paths" || commit_rc=$?
            if head=$( (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE; git rev-parse --verify -q HEAD) ); then
                printf '%s\n' "$head" > "$dir/head" || exit 1
            fi
            exit "$commit_rc" ;;
        add|rm)
            member=$(jq -er .fields.member "$dir/request") || exit 1
            _group_require_current
            if [ "$verb" = add ]; then
                if [ -n "$replay" ] && _group_has_member "$member"; then
                    _group_added "$member" no
                else
                    _group_add "$member" --consent no
                fi
            elif [ -n "$replay" ] && ! _group_has_member "$member"; then
                _group_removed "$member"
            else
                _group_rm "$member"
            fi ;;
        mail-read) _vet_current_session; _mail_read bounded ;;
        msg)
            local value
            local -a mail_args=()
            while IFS= read -r -d '' value; do mail_args+=("$value"); done \
                < <(jq -j '.fields | (.to,.kind,.reply,.body) | .,"\u0000"' "$dir/request")
            [ "${#mail_args[@]}" = 4 ] || exit 1
            _vet_current_session
            _MAIL_GROUP_LITERAL=yes _mail_send "${mail_args[@]}" ;;
        task)
            local value
            local -a task_args=()
            while IFS= read -r -d '' value; do task_args+=("$value"); done \
                < <(jq -j '.fields | (.member,.body) | .,"\u0000"' "$dir/request")
            [ "${#task_args[@]}" = 2 ] || exit 1
            _group_require_current
            _vet_current_session
            _group_task_run "${task_args[@]}" ;;
        mark)
            local value
            local -a mark_args=()
            while IFS= read -r -d '' value; do mark_args+=("$value"); done \
                < <(jq -j '.fields | (.kind,.value) | .,"\u0000"' "$dir/request")
            [ "${#mark_args[@]}" = 2 ] || exit 1
            if [ -n "$replay" ]; then _mark_replay "${mark_args[@]}"; else run_mark "${mark_args[@]}"; fi ;;
        task-archive)
            # Claude Code gives its hooks the list id and the config folder
            # it runs with. A hook without them works out another store.
            local archive_op store here
            archive_op=$(jq -er .fields.op "$dir/request") && store=$(jq -er .fields.store "$dir/request") || exit 1
            here=$(_task_store_dir) || exit 1
            [ "$here" = "$store" ] ||
                error "cs -archive-tasks: the task list here is $here, and the request names $store; nothing archived"
            _vet_current_session
            case "$archive_op" in
                run) run_archive_tasks run ;;
                *) run_archive_tasks answer "$archive_op" ;;
            esac ;;
        *) exit 1 ;;
    esac
)

_group_request_run() (
    [ "$#" = 2 ] || { echo "Usage: cs -group-requests <group> <nonce>" >&2; exit 1; }
    local group="$1" launch="$2" top slot journal seq id dir parent verb intent replay="" rc=0 job=""
    validate_session_name "$group"
    [[ "$launch" =~ ^[0-9a-f]{32}$ ]] ||
        { _request_error "cs -group-requests" "$launch is not a launch nonce"; exit 1; }
    journal="$SESSIONS_ROOT/.groups/requests/$group"
    seq=$(_request_sequence "$journal" "$launch") || exit 1
    id="$launch.$seq"
    dir="$journal/$id"
    _group_launch_matches "$group" "$launch" || { _request_error "$group request $id" "superseded launch"; exit 1; }
    top=$(cd -P -- "$SESSIONS_ROOT/$group" && pwd -P) || exit 1
    slot="$top/.cs/group-requests"
    if [ "$seq" -gt 1 ]; then
        _request_codec retire "$slot" "$top" "$launch" "" "$((seq-1))" group || exit 1
    fi
    [ -e "$slot/$id" ] || [ -L "$slot/$id" ] || [ -d "$dir" ] || exit 0
    for parent in "$SESSIONS_ROOT/.groups" "$SESSIONS_ROOT/.groups/requests" "$journal"; do
        [ -d "$parent" ] || mkdir -m 700 "$parent" || exit 1
        _claim_listable "$parent" || exit 1
    done
    if [ -e "$slot/$id" ] || [ -L "$slot/$id" ]; then
        _request_codec accept "$slot" "$top" "$launch" "" "$seq" group "$journal" >/dev/null || exit 1
    fi
    _group_request_lock "$dir" || exit 1
    _group_launch_matches "$group" "$launch" || { _request_error "$group request $id" "superseded launch"; exit 1; }
    [ "$(_request_sequence "$journal" "$launch")" = "$seq" ] || exit 0
    if [ -e "$slot/$id.ack" ] || [ -L "$slot/$id.ack" ]; then
        _request_codec check-ack "$slot" "$top" "$launch" "" "$seq" group "$journal" &&
            _request_ack "$journal" "$launch" "$seq" &&
            _request_codec retire "$slot" "$top" "$launch" "" "$seq" group || exit 1
        exit 0
    fi
    if [ -f "$dir/receipt" ]; then _request_status "$journal" "$launch" "$seq"; exit; fi
    verb=$(jq -er .verb "$dir/request") || exit 1
    intent="$verb"
    if [ -f "$dir/intent" ]; then
        replay=yes
        # Nothing on record tells a message sent, or a commit made, from
        # one never tried, so a replay never tries again.
        [ "$verb" != msg ] && [ "$verb" != commit ] || { _group_uncertain "$id"; exit 1; }
    fi
    local jobdir state
    if [ "$verb" = job-new ]; then
        if [ -n "$replay" ]; then job=$(cat "$dir/intent") || exit 1
        else job="$(date +%s)-$$-$RANDOM"; fi
        _job_id_ok "$job" || exit 1
        intent="$job"
        jobdir="$SESSIONS_ROOT/$group/.cs/local/jobs/$job"
        jq -j .fields.brief "$dir/request" > "$dir/brief.md" || exit 1
        if [ -n "$replay" ] && { [ -e "$jobdir" ] || [ -L "$jobdir" ]; }; then
            state=$(jq -r 'if .fields.self then "taken" else "new" end' "$dir/request")
            _claim_listable "$jobdir" && _claim_has "$jobdir" brief.md &&
                cmp -s "$dir/brief.md" "$jobdir/brief.md" &&
                [ "$(_job_state "$SESSIONS_ROOT/$group" "$job")" = "$state" ] ||
                { _group_uncertain "$id"; exit 1; }
        fi
    elif [ "$verb" = spawn ]; then
        if [ -n "$replay" ]; then intent=$(cat "$dir/intent") || exit 1
        else intent=$(_spawn_new_token) || exit 1; fi
        [[ "$intent" =~ ^[0-9a-f]{32}$ ]] || exit 1
    elif [ "$verb" = job-close ] || [ "$verb" = job-send ]; then
        job=$(jq -er .fields.id "$dir/request") || exit 1
    fi
    if [ -n "$replay" ] && [ -s "$dir/steps" ]; then
        local steps detail sent
        steps=$(cat "$dir/steps") && _group_step_complete "$verb" "$steps" ||
            { _group_uncertain "$id"; exit 1; }
        # A job-send's mail is also a line of its job's sent file.
        if [ "$verb" = job-send ] && [[ "$steps" = "begun mail"* ]]; then
            _job_id_ok "$job" || exit 1
            detail=${steps##* }
            sent="$top/.cs/local/jobs/$job/sent"
            if ! awk -F '\t' -v id="$detail" '$2=="mail" && $3==id {found=1} END {exit !found}' "$sent" 2>/dev/null; then
                cs_append_inside "$sent" printf '%s\t%s\t%s\n' "$(date +%s)" mail "$detail" || exit 1
            fi
        fi
        if [[ "$steps" = *$'\nfailed '* ]]; then rc=1; fi
        _group_request_finish "$dir" "$rc" "$job" && _request_status "$journal" "$launch" "$seq"
        exit
    fi
    _group_request_intent || exit 1
    export CLAUDE_SESSION_NAME="$group" CLAUDE_SESSION_DIR="$top" CLAUDE_SESSION_META_DIR="$top/.cs"
    # Reading moves the listed files to cur/. A second read would replace
    # their listing with an empty inbox or newly arrived mail.
    if [ "$verb" != mail-read ] || [ -z "$replay" ] || [ ! -s "$dir/out" ]; then
        _group_request_execute > "$dir/out" 2> "$dir/err" || rc=$?
    fi
    [ "$rc" -lt 128 ] || exit "$rc"
    if [ -s "$dir/steps" ] && ! _group_step_complete "$verb" "$(<"$dir/steps")"; then
        _group_uncertain "$id"
        exit 1
    fi
    local head=-
    if [ -f "$dir/head" ]; then head=$(cat "$dir/head") || exit 1; fi
    _group_request_finish "$dir" "$rc" "$job" "$head" || exit 1
    _request_status "$journal" "$launch" "$seq"
)

_group_request_handles() {
    case "${1:-}" in
        -spawn|-mark|-archive-tasks|-request-status|-request-resume|-request-ack) return 0 ;;
        -commit-paths) shift; _group_commit_form "$@"; return ;;
        -group) case "${2:-}" in job-new|job-close|job-send|open|list|add|rm|reconcile|control|task) return 0 ;; esac ;;
        -msg) case "${2:-}" in log|thread) return 1 ;; *) return 0 ;; esac ;;
    esac
    return 1
}

# The one cs -commit-paths form a sandboxed coordinator queues: a self job's
# commit, --job without --accept-head. Every other form stays refused.
_group_commit_form() {
    local job=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --accept-head) return 1 ;;
            --job) job=yes; shift ;;
            -m|--since|--within|--snapshot|--leave-file|--include-dirty) shift ;;
        esac
        [ "$#" -eq 0 ] || shift
    done
    [ -n "$job" ]
}

_group_request_sandboxed() {
    local group="${CLAUDE_SESSION_NAME:-}"
    ( validate_session_name "$group" ) >/dev/null 2>&1 &&
        _group_launch_matches "$group" "$CS_GROUP_LAUNCH" || return 1
    _group_probe_denied "$group"
}

_group_probe_denied() {
    local dir="$SESSIONS_ROOT/.groups/launch/$1"
    [ -d "$dir" ] && _probe_denied "$dir"
}

# Whether this process cannot make a file in <dir>, as one whose sandbox
# denies writes there.
_probe_denied() {  # dir
    local probe="$1/.probe.$$"
    if ( set -C; : > "$probe" ) 2>/dev/null; then
        unlink "$probe" || exit 1
        return 1
    fi
    return 0
}

_group_submit() {
    local top="${slot%/.cs/group-requests}" id="$launch.$seq"
    [ -d "$top/.cs" ] && [ ! -L "$top/.cs" ] || return 1
    [ -d "$slot" ] || mkdir -m 700 "$slot" || return 1
    _request_submit "$slot" "$top" "$launch" "" "$seq" group "$@" >/dev/null || return 1
    printf 'request %s queued; its result comes back after this command\n' "$id"
}

_group_request_cli() {
    local group="$CLAUDE_SESSION_NAME" launch="$CS_GROUP_LAUNCH" top slot journal seq id
    local _GROUP_SUBMIT=yes
    top=$(cd -P -- "$SESSIONS_ROOT/$group" && pwd -P) || return 1
    slot="$top/.cs/group-requests"
    journal="$SESSIONS_ROOT/.groups/requests/$group"
    seq=$(_request_sequence "$journal" "$launch") || return 1
    id="$launch.$seq"
    case "$1" in
        -spawn) shift; _group_require_current; run_spawn "$@" ;;
        -group) shift; run_group "$@" ;;
        -commit-paths) shift; _group_submit commit "$@" ;;
        -mark) shift; run_mark "$@" ;;
        -archive-tasks)
            local store
            store=$(_task_store_dir) || return 1
            case "$#:$2:${3:-}" in
                2:run:) _group_submit task-archive run "$store" ;;
                3:answer:yes|3:answer:no) _group_submit task-archive "$3" "$store" ;;
                *) error "Usage: cs -archive-tasks plan|run|answer yes|no" ;;
            esac ;;
        -msg)
            shift
            local kind=text body="" reply_thread="" target="${1:-}"
            case "$target" in
                "") _group_submit mail-read; return ;;
                --reply|-r) target="" ;;
                *) validate_session_ref "$target"; shift ;;
            esac
            _mail_parse "$@"
            case "$kind" in notify|task|text|result) ;; *) error "Unknown kind: $kind (notify|task|text|result)" ;; esac
            [ -n "$body" ] || error "cs -msg needs a non-empty body"
            local bytes
            bytes=$(printf '%s' "$body" | wc -c | tr -d '[:space:]') || return 1
            if [ "$bytes" -gt 8192 ]; then
                _request_error "cs -msg" "the body is $bytes bytes; a sandboxed group sends at most 8192"
                return 1
            fi
            _group_submit msg "$target" "$kind" "$reply_thread" "$body" ;;
        -request-status)
            if [ -f "$journal/$id/receipt" ]; then _request_status "$journal" "$launch" "$seq"
            elif [ -f "$journal/$id/request" ]; then echo pending
            elif [ -f "$slot/$id" ]; then echo submitted
            elif [ -d "$journal/$id" ]; then _request_error "$id" "incomplete acceptance, missing request"
            else echo idle; fi ;;
        -request-ack)
            [ "$#" = 2 ] && [ "$2" = "$id" ] ||
                { _request_error "$id" "acknowledgement does not match ${2:-missing ID}"; return 1; }
            [ -f "$journal/$id/receipt" ] || { _request_error "$id" "no receipt to acknowledge"; return 1; }
            _request_codec ack "$slot" "$top" "$launch" "" "$seq" group "$journal" ;;
        -request-resume)
            [ -f "$slot/$id" ] || [ -f "$journal/$id/request" ] ||
                { _request_error "$id" "no request to resume"; return 1; }
            _request_codec resume "$slot" "$top" "$launch" "" "$seq" group ;;
    esac
}

_group_reconcile() (
    local op="${1:-}" label="cs -group reconcile" dir result
    if [ -n "${_GROUP_SUBMIT:-}" ] || _group_probe_denied "$_GROUP_NAME"; then
        _request_error "$_GROUP_NAME" "reconcile needs your approval; type: !cs -group reconcile $op"
        exit 1
    fi
    dir="$SESSIONS_ROOT/.groups/requests/$_GROUP_NAME/$op"
    [ "$#" = 1 ] && [[ "$op" =~ ^[0-9a-f]{32}\.[1-9][0-9]*$ ]] &&
        _claim_listable "${dir%/*}" && _claim_listable "$dir" && _claim_has "$dir" intent ||
        { _request_error "$label" "$_GROUP_NAME has no operation $op"; exit 1; }
    _group_request_lock "$dir" 2>/dev/null ||
        { _request_error "$label" "operation $op is running; nothing to reconcile"; exit 1; }
    [ ! -e "$dir/receipt" ] ||
        { _request_error "$label" "operation $op has a receipt; nothing to reconcile"; exit 1; }
    result=$(jq -cn --arg op "$op" --arg found "$(<"$dir/intent")" \
        '{operation:$op,state:"reviewed-uncertain",head:"-",reviewer:"user",found:$found}') || exit 1
    _request_once "$dir/receipt" "$result" && printf '%s\n' "$result"
)
