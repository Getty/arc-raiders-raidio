package ARCQA;
# Core QA-generation logic shared by the runners. MiniMax via Langertha.
use strict;
use warnings;
use v5.36;
use Exporter 'import';
our @EXPORT_OK = qw( clean_source build_engine generate tier_for outpath );
use JSON::MaybeXS qw( encode_json );
use Langertha::Engine::MiniMax;

sub clean_source {
  my ($file) = @_;
  open my $fh, '<:encoding(UTF-8)', $file or die "open $file: $!";
  my $raw = do { local $/; <$fh> };
  close $fh;
  my ($url)   = $raw =~ /^source:\s*(\S+)/m;
  my ($title) = $raw =~ /^title:\s*(.+)$/m;
  $title //= $file;
  $raw =~ s/\A---\n.*?\n---\n//s;                  # drop frontmatter
  my @keep;
  my $trow = 0;       # consecutive rows in the current table
  my $ttot = 0;       # total table rows kept across the whole page
  my $tcap = $ENV{QA_TABLE_CAP} // 16;   # hard global cap on table rows per page
  for my $line (split /\n/, $raw) {
    next if $line =~ /\.mw-parser-output/;          # injected CSS
    next if $line =~ /^\s*\[?!\[\]?\]?\(.*\)\s*$/;   # bare image markdown
    # cap tables: huge crafting/usage tables make the reasoning model run away
    if ($line =~ /^\s*\|/) {
      $trow++;
      next if $trow > 6;                 # at most 6 rows per individual table
      next if $ttot >= $tcap;            # and a hard global budget per page
      push(@keep, '| ...(table truncated)... |'), next if $trow == 6;
      $ttot++;
    } else {
      $trow = 0;
    }
    push @keep, $line;
  }
  my $text = join "\n", @keep;
  $text =~ s/\n{3,}/\n\n/g;
  $text =~ s/^\s+|\s+$//g;
  $text = substr($text, 0, 9000);
  return ($title, $url, $text);
}

sub build_engine {
  return Langertha::Engine::MiniMax->new(
    api_key            => $ENV{MINIMAX_API_KEY},
    model              => $ENV{QA_MODEL} // 'MiniMax-M2.5-highspeed',
    response_format    => { type => 'json_object' },
    response_size      => ($ENV{QA_MAXTOK} // 3000),  # HARD output cap: stops runaway generation
    user_agent_timeout => ($ENV{QA_TIMEOUT} // 90),   # backstop (LWP timeout is between-packets only)
  );
}

sub tier_for {
  my $p = shift;
  $p =~ s{^scraps/}{};
  return 'A' if $p =~ m{^(?:en\.wikipedia\.org|arcraiders\.com|store\.steampowered)};
  return 'B' if $p =~ m{^(?:arcraiders\.wiki|arc-raiders\.fandom|arcraiders-wiki\.de)} || $p =~ /fextralife/;
  return 'C';
}

sub outpath { my $p = shift; $p =~ s{^scraps/}{}; $p =~ s/\.md$/.qa.jsonl/; return "dataset/raw/$p"; }

my $SYS = <<'SYS';
You generate a question-answer dataset for a FACTUAL ARC Raiders game assistant.
You are given one source document. Produce AT MOST 10 grounded QA pairs.

Hard rules:
- Generate at most 10 QA pairs total. Be SELECTIVE — pick the most useful facts.
- Do NOT enumerate every row of large crafting/usage tables; summarise instead
  (e.g. one QA about what the item is used to craft, not one per recipe).
- Every answer must be fully supported by the document. Never invent facts.
- "evidence" must be a verbatim substring of the document.
- Prefer concrete, checkable facts (stats, drops, locations, mechanics, lore).
- Skip navigation, image captions, and boilerplate.
- Questions and answers MUST be in English even if the document is in another language;
  keep game proper nouns (Raider, Topside, Speranza, item names) as in the source.
- If the document has no useful factual content, return {"qa": []}.

Each QA object MUST have exactly these keys:
  question, answer, qa_type (factual|mechanic|lore|temporal|strategy),
  evidence (verbatim quote from the document),
  as_of ("2026-06-19" for volatile facts like stats/balance, or null for stable lore),
  confidence (0.0-1.0)

Output ONLY a JSON object: {"qa": [ {...}, ... ]}. No prose, no code fences.
SYS

sub generate {
  my ($mm, $title, $url, $text, $tier) = @_;
  my $user = "SOURCE TITLE: $title\nSOURCE URL: " . ($url // 'n/a')
           . "\nTIER: $tier\n\n--- DOCUMENT ---\n$text\n--- END ---";
  my $timeout = $ENV{QA_TIMEOUT} // 150;
  my $tries   = $ENV{QA_TRIES}   // 5;

  my ($resp, $err, $delay) = (undef, undef, 4);
  for my $attempt (1 .. $tries) {
    $resp = eval {
      local $SIG{ALRM} = sub { die "timeout\n" };
      alarm $timeout;
      my $r = $mm->simple_chat(
        { role => 'system', content => $SYS },
        { role => 'user',   content => $user },
      );
      alarm 0; $r;
    };
    alarm 0;
    $err = $@;
    last unless $err;
    last if $attempt == $tries;
    sleep $delay;
    $delay = $delay * 2 + int(rand 4);
  }
  die "chat failed: $err" if $err;

  my $txt = ref $resp && $resp->can('content') ? $resp->content : "$resp";
  my $data = $mm->decode_loose_json($txt);
  die "unparseable JSON\n" unless $data && ref $data eq 'HASH' && ref $data->{qa} eq 'ARRAY';

  (my $slug = lc $title) =~ s/[^a-z0-9]+/-/g; $slug =~ s/^-|-$//g; $slug ||= 'page';
  (my $hay = $text) =~ s/\s+/ /g;
  my (@rows, $i);
  for my $qa (@{ $data->{qa} }) {
    next unless ref $qa eq 'HASH' && $qa->{question} && $qa->{answer} && $qa->{evidence};
    my $ev = $qa->{evidence}; $ev =~ s/\s+/ /g;
    next unless index($hay, substr($ev, 0, 60)) >= 0;   # groundedness gate
    $i++;
    push @rows, {
      id          => sprintf('%s-%03d', $slug, $i),
      question    => $qa->{question},
      answer      => $qa->{answer},
      qa_type     => $qa->{qa_type} // 'factual',
      source_tier => $tier,
      source_url  => $url // '',
      evidence    => $qa->{evidence},
      as_of       => $qa->{as_of},
      confidence  => ($qa->{confidence} // 0) + 0,
    };
  }
  return \@rows;
}

1;
