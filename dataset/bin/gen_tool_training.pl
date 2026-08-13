#!/usr/bin/env perl
# Synthetic TOOL-USE / function-calling training data generator -- GENERIC ENGINE.
#
# The engine is MCP-agnostic: it knows nothing about ARC Raiders or MetaForge. You
# feed it a SPEC file describing one MCP's tool surface, and it emits training
# conversations for those tools. Point it at a different spec -> different MCP ->
# different training data, no engine change. (This is the "generate based on
# different MCPs" requirement -- the MCP server itself need not exist yet.)
#
# A spec is a Perl file that `do`-returns a hashref:
#   {
#     system     => "system prompt for the assistant",
#     tools      => [ {type=>'function', function=>{name,description,parameters}}, ... ],  # == MCP tools/list
#     generators => [ sub { my ($db) = @_; return @cases }, ... ],
#   }
# Each CASE is: { tool=>name, args=>{...}, result=>{...}, questions=>[...], answer=>"..." }
# The engine turns every (case x question phrasing) into one conversation:
#   system -> user(question) -> assistant(tool_call: tool,args) -> tool(result) -> assistant(answer)
# Output: OpenAI/ShareGPT chat-with-tools JSONL (one conversation per line), each line
# also carrying the spec's full `tools` array.
#
# Usage:
#   gen_tool_training.pl --spec dataset/tooluse/spec.metaforge.pl
#   gen_tool_training.pl --spec ... --data dataset/tooluse/items.hybrid.json --out FILE
#   gen_tool_training.pl --spec ... --sample 4      # pretty-print N, write nothing
use strict;
use warnings;
use v5.36;
use JSON::MaybeXS qw( encode_json decode_json );
use List::Util qw( first );

my %opt = (sample => 0, out => 'dataset/tooluse/arc-tooluse.jsonl',
           data => 'dataset/tooluse/items.hybrid.json', spec => undef);
while (@ARGV) {
  my $a = shift @ARGV;
  if    ($a eq '--sample') { $opt{sample} = shift @ARGV // 4 }
  elsif ($a eq '--out')    { $opt{out}    = shift @ARGV }
  elsif ($a eq '--data')   { $opt{data}   = shift @ARGV }
  elsif ($a eq '--spec')   { $opt{spec}   = shift @ARGV }
  else  { die "unknown arg: $a\n" }
}
die "need --spec FILE\n" unless $opt{spec};

# ---- load data backend ----
open my $df, '<:raw', $opt{data} or die "open data $opt{data}: $!";
my $db = decode_json(do { local $/; <$df> }); close $df;

# ---- load MCP spec (tools + generators) ----
my $specpath = $opt{spec} =~ m{^/} ? $opt{spec} : "./$opt{spec}";   # '.' no longer in @INC
my $spec = do { my $s = do $specpath; die "spec error ($opt{spec}): $@$!\n" unless ref $s eq 'HASH'; $s };
die "spec needs system/tools/generators\n"
  unless $spec->{system} && ref $spec->{tools} eq 'ARRAY' && ref $spec->{generators} eq 'ARRAY';

my $cid = 0;
# A case is one of:
#   single-step:  { tool, args, result, questions, answer }
#   multi-step:   { steps => [ {tool,args,result}, ... ], questions, answer }
#   negative:     { questions, answer }                      (assistant answers, no tool)
sub trace {
  my ($case) = @_;
  my @msgs = (
    { role => 'system', content => $spec->{system} },
    { role => 'user',   content => $case->{_q} },
  );
  my @steps = $case->{steps} ? @{ $case->{steps} }
            : defined $case->{tool} ? ({ tool => $case->{tool}, args => $case->{args}, result => $case->{result} })
            : ();
  for my $s (@steps) {
    my $id = 'call_' . sprintf('%04d', ++$cid);
    push @msgs, { role => 'assistant', content => undef, tool_calls => [
      { id => $id, type => 'function',
        function => { name => $s->{tool}, arguments => encode_json($s->{args}) } } ] };
    push @msgs, { role => 'tool', tool_call_id => $id, name => $s->{tool},
        content => encode_json($s->{result}) };
  }
  push @msgs, { role => 'assistant', content => $case->{answer} };
  return { messages => \@msgs, tools => $spec->{tools} };
}

# ---- run generators ----
my @traces; my %per;
for my $gen (@{ $spec->{generators} }) {
  for my $case ($gen->($db)) {
    next unless ref $case eq 'HASH' && $case->{answer} && ref $case->{questions} eq 'ARRAY';
    # label for the breakdown: explicit, else single tool, else chain/none
    my $label = $case->{_label}
              // ($case->{steps} ? 'chain:' . join('+', map { $_->{tool} } @{ $case->{steps} })
                  : $case->{tool} // 'no_tool');
    for my $q (@{ $case->{questions} }) {
      push @traces, trace({ %$case, _q => $q });
      $per{$label}++;
    }
  }
}

# ---- output ----
if ($opt{sample}) {
  binmode STDOUT;
  my $n = $opt{sample} > @traces ? @traces : $opt{sample};
  my $pp = JSON::MaybeXS->new(pretty => 1, canonical => 1, utf8 => 1);
  # show compact (drop the big tools array) for readability
  for my $t (@traces[0 .. $n-1]) {
    my %c = %$t; delete $c{tools};
    print $pp->encode(\%c);
  }
  printf STDERR "(%d traces total; showing %d, tools[] omitted)\n", scalar @traces, $n;
  exit 0;
}

require File::Path; File::Path::make_path('dataset/tooluse');
open my $w, '>:raw', $opt{out} or die "write $opt{out}: $!";
print $w encode_json($_), "\n" for @traces;
close $w;
printf "DONE: %d tool-use traces -> %s\n", scalar @traces, $opt{out};
printf "  %-16s %d\n", $_, $per{$_} for sort keys %per;
