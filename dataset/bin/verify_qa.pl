#!/usr/bin/env perl
# Adversarial verify stage: a second MiniMax pass judges whether each answer is
# fully supported by its evidence (and is a non-trivial, well-formed QA).
# Reads raw QA JSONL files, writes the survivors to dataset/verified/, plus a report.
# Usage: verify_qa.pl <raw_dir|jsonl ...>
#   env: QA_MODEL (default MiniMax-M3), VERIFY_BATCH (default 8)
use strict;
use warnings;
use v5.36;
use JSON::MaybeXS qw( encode_json decode_json );
use File::Basename qw( dirname );
use File::Path qw( make_path );
use File::Find qw( find );
use Langertha::Engine::MiniMax;

my @inputs = @ARGV or die "usage: verify_qa.pl <raw_dir|jsonl ...>\n";
my $BATCH = $ENV{VERIFY_BATCH} // 8;

# collect jsonl files
my @files;
for my $in (@inputs) {
  if (-d $in) { find(sub { push @files, $File::Find::name if /\.qa\.jsonl$/ }, $in); }
  elsif (-f $in) { push @files, $in; }
}
@files = sort @files;
die "no input qa.jsonl found\n" unless @files;

my $mm = Langertha::Engine::MiniMax->new(
  api_key         => $ENV{MINIMAX_API_KEY},
  model           => $ENV{QA_MODEL} // 'MiniMax-M3',
  response_format => { type => 'json_object' },
);

my $sys = <<'SYS';
You are a strict fact-checker for a game QA dataset. For each item you get a
question, an answer, and an evidence quote. Decide for EACH item:
- supported: true only if the answer is fully and correctly supported by the
  evidence quote alone (no extra claims, no contradiction).
- keep: true only if supported AND the QA is non-trivial and well-formed
  (a real question with an informative answer).
Return ONLY JSON: {"verdicts":[{"id":"...","supported":true,"keep":true,"reason":"..."}]}.
SYS

my %report = (kept => 0, dropped => 0, files => 0);
make_path('dataset/verified');
open my $rep, '>:encoding(UTF-8)', 'dataset/verified/_verify_report.txt';

for my $file (@files) {
  open my $fh, '<:encoding(UTF-8)', $file or next;
  my @rows = map { decode_json($_) } grep { /\S/ } <$fh>;
  close $fh;
  next unless @rows;

  my %verdict;
  for (my $i = 0; $i < @rows; $i += $BATCH) {
    my @chunk = @rows[$i .. ($i + $BATCH - 1 < $#rows ? $i + $BATCH - 1 : $#rows)];
    my @items = map {{ id => $_->{id}, question => $_->{question},
                       answer => $_->{answer}, evidence => $_->{evidence} }} @chunk;
    my $resp = $mm->simple_chat(
      { role => 'system', content => $sys },
      { role => 'user', content => 'Judge these items:\n' . encode_json(\@items) },
    );
    my $txt = ref $resp && $resp->can('content') ? $resp->content : "$resp";
    my $data = $mm->decode_loose_json($txt);
    if ($data && ref $data->{verdicts} eq 'ARRAY') {
      $verdict{$_->{id}} = $_ for @{ $data->{verdicts} };
    }
  }

  # write survivors mirroring the raw path under verified/
  (my $outrel = $file) =~ s{^dataset/raw/}{};
  my $out = "dataset/verified/$outrel";
  make_path(dirname($out));
  open my $w, '>:encoding(UTF-8)', $out or next;
  my ($kept, $dropped) = (0, 0);
  for my $row (@rows) {
    my $v = $verdict{ $row->{id} };
    if ($v && $v->{keep}) {
      $row->{verified} = \1;
      print $w encode_json($row), "\n";
      $kept++;
    } else {
      $dropped++;
      print $rep "DROP $row->{id}: " . ($v->{reason} // 'no verdict') . "\n";
    }
  }
  close $w;
  unlink $out if $kept == 0;   # don't leave empty files
  $report{kept} += $kept; $report{dropped} += $dropped; $report{files}++;
  warn "[verify] $file: kept=$kept dropped=$dropped\n";
}
print $rep "=== kept=$report{kept} dropped=$report{dropped} files=$report{files} ===\n";
close $rep;
warn "[verify] DONE kept=$report{kept} dropped=$report{dropped}\n";
