# -*- mode: cperl; tab-width: 8; indent-tabs-mode: nil; basic-offset: 2 -*-
# vim:ts=8:sw=2:et:sta:sts=2
#########
# Generate a throwaway ClearPress application with bin/clearpress, for
# tests which need to exercise generated code (standalone server,
# templates, cgi-bin script).
#
package t::scaffold;
use strict;
use warnings;
use Carp;
use Cwd qw(abs_path);
use File::Temp qw(tempdir);
use File::Spec;
use POSIX ();
use base qw(Exporter);

our $VERSION = q[2026.12.13];
our @EXPORT_OK = qw(scaffold run_cgi perl_cmd);

my $LIB = abs_path('lib');

sub perl_cmd {
  my $lib = $LIB;
  return ($^X, '-T', "-I$lib");
}

#########
# in a forked child: drop any tied handles (e.g. left by t::request),
# redirect output and exec. Never return into the test script.
#
sub _child_exec {
  my ($dir, $quiet_stdout, @cmd) = @_;
  untie *STDIN;
  untie *STDOUT;
  untie *STDERR;
  my $ok = eval {
    chdir $dir or croak qq[chdir $dir: $!];
    open STDIN, '<', File::Spec->devnull or croak $!; ## no critic (RequireBriefOpen)
    if($quiet_stdout) {
      open STDOUT, '>', File::Spec->devnull or croak $!; ## no critic (RequireBriefOpen)
    }
    open STDERR, '>', File::Spec->devnull or croak $!; ## no critic (RequireBriefOpen)
    exec @cmd or croak qq[exec: $!];
  };
  POSIX::_exit(127);
}

sub scaffold {
  my ($app, $structure) = @_;
  $app       ||= 'Demo';
  $structure ||= 'child(name)';

  my $bin = abs_path('bin/clearpress');
  my $dir = tempdir(CLEANUP => 1);

  my $pid = fork;
  croak qq[fork: $!] if !defined $pid;

  if(!$pid) {
    _child_exec($dir, 1, perl_cmd(), $bin, '--driver', 'SQLite', '--yes', '--new', $app, $structure);
  }

  waitpid $pid, 0;
  if($?) {
    croak qq[scaffolding $app failed: $?];
  }

  return "$dir/$app";
}

#########
# run the generated cgi-bin script with the given environment.
# returns (exit status, stdout)
#
sub run_cgi {
  my ($appdir, $app, $env) = @_;

  my $out = q[];
  my $pid = open my $fh, q[-|];
  croak qq[fork: $!] if !defined $pid;

  if(!$pid) {
    %ENV = (%{$env}, PATH => '/bin:/usr/bin'); ## no critic (RequireLocalizedPunctuationVars)
    _child_exec($appdir, 0, perl_cmd(), "cgi-bin/$app");
  }

  local $/ = undef;
  $out = <$fh>;
  close $fh;

  return ($? >> 8, $out);
}

1;
