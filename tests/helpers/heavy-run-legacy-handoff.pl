use strict;
use warnings;
use Fcntl qw(:flock);
use File::Path qw(make_path);
use IO::Handle ();
use POSIX qw(WNOHANG);
use Time::HiRes qw(time sleep);

sub write_file {
    my ($path, $body) = @_;
    open(my $file, ">", $path) or die $!;
    print $file $body;
    close($file) or die $!;
}

sub read_file {
    my ($path) = @_;
    open(my $file, "<", $path) or die $!;
    local $/;
    return scalar <$file>;
}

sub await {
    my ($ready, $description) = @_;
    my $deadline = time() + 15;
    until ($ready->()) {
        die "Timed out waiting for $description\n" if time() >= $deadline;
        sleep(0.05);
    }
}

my ($source, $state, $fixture, $scenario) = @ARGV;
$scenario //= "handoff";
die "Unknown handoff fixture scenario\n" unless $scenario =~ /^(?:handoff|v2|v2-overlap|exclusive-select|exclusive-open)$/;
my $v2 = $scenario =~ /^v2/;
my $exclusive = $scenario =~ /^exclusive-/;
die "Expected a disposable queue\n" unless $state eq $ENV{HEAVY_RUN_DIR}
    && $state eq "$ENV{BATS_TEST_TMPDIR}/hr" && $fixture eq "$ENV{BATS_TEST_TMPDIR}/handoff";
umask 077;
make_path($fixture, "$state/queue", "$state/slots");
my $code = read_file($source);
my $begin = index($code, "  sub tick {\n");
# In the overlap case the scheduler has already seen the grant. The
# locked slot must count once or the ramp reason becomes "no free slot".
my $boundary = $scenario eq "v2-overlap" ? '    my $gate = read1($gate_open);'
                                         : '    opendir(my $qd, $queue) or return;';
my $scan = index($code, $boundary, $begin);
die "Scheduler scan changed\n" unless $begin >= 0 && $scan > $begin;
substr($code, $scan, 0) = <<'PERL';
    my $handoff_fixture = $ENV{HEAVY_RUN_HANDOFF_FIXTURE};
    my $handoff_tick = !-e "$handoff_fixture/decision";
    if ($handoff_tick && $ENV{HEAVY_RUN_HANDOFF_SCENARIO} !~ /^exclusive-/) {
      put("$handoff_fixture/before-scan", "ready\n") or die "Could not mark scheduler scan\n";
      my $deadline = Time::HiRes::time() + 15;
      until (-e "$handoff_fixture/slot-held") {
        die "Timed out waiting for slot handoff\n" if Time::HiRes::time() >= $deadline;
        select(undef, undef, undef, 0.05);
      }
    }
PERL
my $after = index($code, "    # Pause marks:", $scan);
die "Scheduler decision boundary changed\n" unless $after > $scan;
substr($code, $after, 0) = <<'PERL';
    if ($handoff_tick) {
      my $reason = read1("$queue/$name.why");
      my $grant = read1("$queue/$name.grant");
      put("$handoff_fixture/decision", "$reason\n$grant\n") or die "Could not mark scheduler decision\n";
    }
PERL
my $scheduler = "$fixture/scheduler";
write_file($scheduler, $code);
chmod(0700, $scheduler) or die $!;

my $name = sprintf("%010d-%d", 1, $$);
my $ticket = "$state/queue/$name";
open(my $waiting, ">", $ticket) or die $!;
flock($waiting, LOCK_EX | LOCK_NB) or die $!;
my $command = $exclusive ? "legacy [exclusive]" : "legacy";
print $waiting "pid=$$ cwd=fixture cmd=$command\nwait=waiting\nproject=fixture-old\n";
print $waiting "kind=v2\nexclusive=0\n" if $v2;
$waiting->flush or die $!;
write_file("$state/gate-open", "$name\n") if !$v2 && $scenario ne "exclusive-select";
write_file("$ticket.grant", "s2\n") if $v2;

my $child = fork();
die "Could not start scratch scheduler: $!\n" unless defined $child;
if ($child == 0) {
    close($waiting);
    $ENV{HEAVY_RUN_HANDOFF_FIXTURE} = $fixture;
    $ENV{HEAVY_RUN_HANDOFF_SCENARIO} = $scenario;
    $ENV{HEAVY_RUN_WAIT_LOG} = "$state/waits.log";
    exec($scheduler, "/bin/sh", "-c", 'printf "young\n" >> "$1"', "fixture", "$fixture/ran") or die $!;
}

my ($domain, $slot, $decision, $early);
eval {
    if (!$exclusive) {
        await(sub { -e "$fixture/before-scan" }, "scheduler scan");
        open($domain, ">>", "$state/lock") or die $!;
        flock($domain, LOCK_SH | LOCK_NB) or die $!;
        my $path = $v2 ? "$state/slots/s2" : "$state/slots/1";
        open($slot, ">>", $path) or die $!;
        flock($slot, LOCK_EX | LOCK_NB) or die $!;
        write_file("$path.owner", "00:00:00 pid=$$ cwd=fixture cmd=legacy\nproject=fixture-old\nstart=1\n");
        if ($v2) {
            write_file("$state/last-start", "");
            unlink("$ticket.grant") or die $!;
        }
        unlink($ticket) or die $!;
        close($waiting) or die $!;
        write_file("$fixture/slot-held", "held\n");
    }
    await(sub { -e "$fixture/decision" }, "scheduler decision");
    $decision = read_file("$fixture/decision");
    $early = -e "$fixture/ran";
    if ($exclusive) {
        die "Expected the gate to select the older exclusive ticket\n"
            unless read_file("$state/gate-open") eq "$name\n";
        unlink($ticket) or die $!;
        close($waiting) or die $!;
    }
};
my $fixture_error = $@;
close($slot) if defined $slot;
close($domain) if defined $domain;
if ($fixture_error) {
    kill("TERM", $child);
    waitpid($child, 0);
    die $fixture_error;
}
my $status;
eval {
    await(sub {
        return 0 if waitpid($child, WNOHANG) == 0;
        $status = $?;
        return 1;
    }, "younger command after slot release");
};
if ($@) {
    my $error = $@;
    kill("TERM", $child);
    waitpid($child, 0);
    die $error;
}
die "Younger command failed after slot release\n" unless $status == 0;
die "Expected one younger command\n" unless read_file("$fixture/ran") eq "young\n";
my ($reason, $grant) = split(/\n/, $decision, -1);
if ($v2) {
    die "Expected ramp and no grant before release, received reason '$reason', grant '$grant'\n"
        unless $reason =~ /^ramp: last run started [0-4]s ago, next after 5s$/ && $grant eq "" && !$early;
    exit 0;
}
my $expected = $exclusive ? "an exclusive run is active" : "no free slot (1/1 busy)";
die "Expected '$expected' and no grant before release; received reason '$reason', grant '$grant'\n"
    unless $reason eq $expected && $grant eq "" && !$early;
print $exclusive ? "Observed the exclusive reservation; younger command ran once after release.\n"
                 : "Observed the legacy slot before grant; younger command ran once after release.\n";
