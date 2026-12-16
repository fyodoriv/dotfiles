#!/usr/bin/perl
# Start every given hook at once with one payload on stdin, as Claude Code does
# for one Bash call, and time each run until the last hook ends (#921).
#
#   scripts/bash-hooks-benchmark.pl [--runs N] [--payload JSON] HOOK...
#
# Prints: hooks=<count> runs=<N> p50_ms=<ms> p95_ms=<ms> max_ms=<ms> cpu_ms=<ms>
# A percentile is the nearest-rank value of the sorted run times. cpu_ms is the
# user plus system time of all hook processes, per run.
use strict;
use warnings;
use Getopt::Long;
use Time::HiRes qw(time);

my $runs = 20;
my $payload = '{"session_id":"bench","transcript_path":"/tmp/bench.jsonl",'
  . '"cwd":"/tmp","permission_mode":"default","hook_event_name":"PreToolUse",'
  . '"tool_name":"Bash","tool_input":{"command":"git status --short",'
  . '"description":"Show working tree status"}}';
GetOptions('runs=i' => \$runs, 'payload=s' => \$payload)
  or die "usage: $0 [--runs N] [--payload JSON] HOOK...\n";
my @hooks = @ARGV;
die "usage: $0 [--runs N] [--payload JSON] HOOK...\n" unless @hooks && $runs > 0;

my @times;
my (undef, undef, $cpu_user0, $cpu_sys0) = times;
for (1 .. $runs) {
  my $start = time;
  my @pids;
  for my $hook (@hooks) {
    pipe(my $reader, my $writer) or die "pipe: $!\n";
    my $pid = fork;
    die "fork: $!\n" unless defined $pid;
    if ($pid == 0) {
      close $writer;
      open STDIN, '<&', $reader or die;
      open STDOUT, '>', '/dev/null' or die;
      open STDERR, '>', '/dev/null' or die;
      exec { $hook } $hook or exit 127;
    }
    close $reader;
    print {$writer} $payload;
    close $writer;
    push @pids, $pid;
  }
  waitpid $_, 0 for @pids;
  push @times, (time - $start) * 1000;
}

my (undef, undef, $cpu_user, $cpu_sys) = times;
my $cpu_ms = ($cpu_user + $cpu_sys - $cpu_user0 - $cpu_sys0) * 1000 / $runs;
@times = sort { $a <=> $b } @times;
my $rank = sub { $times[ int($_[0] / 100 * @times + 0.999999) - 1 ] };
printf "hooks=%d runs=%d p50_ms=%.0f p95_ms=%.0f max_ms=%.0f cpu_ms=%.0f\n",
  scalar @hooks, $runs, $rank->(50), $rank->(95), $times[-1], $cpu_ms;
