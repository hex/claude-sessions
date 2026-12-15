# ABOUTME: A worker submits one bounded request under its launch and sequence.
# ABOUTME: Only the trusted runner owns accepted bytes and receipts.

# Use a single codec on both sides. A canonical re-encoding rejects duplicate
# keys, trailing input and ambiguous JSON. No shell substitution of path bytes.
_request_codec() {
    perl -Mstrict -Mwarnings -MJSON::PP -MDigest::SHA -MFcntl=:DEFAULT,:mode -MCwd=realpath -MFile::Temp=tempfile -MEncode=decode,FB_CROAK -e '
        my ($mode,$slot,$top,$launch,$gen,$seq,$action,@args)=@ARGV;
        my $limit=1048576;
        my $json=JSON::PP->new->utf8->canonical->max_depth(5);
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
            my ($path)=@_;
            sysopen(my $fh,$path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or die "missing or linked input\n";
            my @s=stat $fh;
            die "invalid request file\n" unless @s && S_ISREG($s[2]) && $s[3]==1 && $s[4]==$<;
            return $fh;
        }
        sub paths {
            my $buf=bounded(shift);
            die "truncated path list\n" if length($buf) && $buf !~ /\0\z/;
            my @p=split /\0/,$buf,-1;
            pop @p;
            return [map {decode("UTF-8",$_,FB_CROAK)} @p];
        }
        sub proof {
            my ($root,$paths)=@_;
            my $sha=Digest::SHA->new(256);
            for my $p (@$paths) {
                die "invalid relative path\n" if ref($p) || $p =~ m{(?:^|/)(?:\.{0,2}|\.git)(?:/|$)|\0}i;
                my $file="$root/$p";
                my $dir=$file;
                while ($dir ne $root) {
                    die "linked path\n" if -l $dir;
                    $dir =~ s{/[^/]+\z}{} or die;
                }
                $sha->add($json->encode($p));
                if (!-e $file) { die unless $!{ENOENT}; $sha->add("deleted"); next }
                my $fh=regular($file);
                $sha->add((stat $fh)[2],Digest::SHA->new(256)->addfile($fh)->digest);
            }
            return $sha->hexdigest;
        }
        die "invalid slot\n" unless $launch =~ /\A[A-Za-z0-9_-]{1,128}\z/ && $seq =~ /\A[1-9][0-9]{0,8}\z/
            && -d $slot && realpath($slot) eq $slot && -d $top && realpath($top) eq $top;
        my $id="$launch.$seq";
        my $dest="$slot/$id";
        my %r=(version=>1,launch=>$launch,generation=>$gen,sequence=>0+$seq,action=>$action);
        die "unsupported action\n" unless $action eq "commit";
        @r{qw(paths leave dirty shared head message job)}=(paths(\*STDIN),[],[],JSON::PP::false,JSON::PP::false,"","");
        while (@args) {
            my $k=shift @args;
            if ($k eq "--accept-head") { $r{head}=JSON::PP::true; next }
            if ($k eq "--accept-shared") { $r{shared}=JSON::PP::true; next }
            die "missing argument\n" unless @args;
            my $v=shift @args;
            if ($k eq "--leave-file") { $r{leave}=paths(regular($v)); next }
            $v=decode("UTF-8",$v,FB_CROAK);
            if ($k eq "--include-dirty") { push @{$r{dirty}},$v }
            elsif ($k eq "--job") { $r{job}=$v }
            elsif ($k eq "-m") { $r{message}=$v }
            else { die "unknown option\n" }
        }
        die "incomplete commit\n" unless length($r{job}) && (length($r{message}) || $r{head});
        $r{digest}=proof($top,$r{paths});
        my $bytes=$json->encode(\%r);
        die "oversized request\n" if length($bytes)>$limit;
        my ($fh,$stage)=tempfile(".submit.XXXXXXXX",DIR=>$slot,UNLINK=>1);
        print {$fh} $bytes or die;
        close $fh or die;
        # Serialize cooperating submitters without a persistent lock file.
        open my $dir,"<",$slot or die;
        flock($dir,2) or die;
        die "slot occupied\n" if -e $dest || -l $dest;
        rename $stage,$dest or die;
        print "queued\n";
    ' -- "$@"
}

_request_submit() { _request_codec submit "$@"; }
