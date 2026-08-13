# Tool-use / function-calling training data

Goal: teach the model to answer factual ARC Raiders questions **by calling a tool**
(MCP) instead of memorising volatile values (damage, prices, recipes). Balance patches
move those numbers — an assistant that queries a tool stays correct; one that learned
them by heart hallucinates stale values.

## Architecture (3 layers)

```
  data source            tool contract (MCP)        synthetic traces
  ───────────            ───────────────────        ────────────────
  WWW::MetaForge   ┐
  (live API: stats,│     spec.<mcp>.pl              gen_tool_training.pl
   value, type)    ├──►  (tools/list + bindings) ──►  system→user→tool_call
  wiki crawl       ┘                                  →tool_result→answer
  (drops, recipes)
        │
        └─ build_item_db.pl ──► items.hybrid.json
```

The **engine is MCP-agnostic**. It knows nothing about ARC Raiders or MetaForge — it
takes a **spec** (a description of an MCP tool surface) and generates training examples
for it. Different MCP → different spec → different training data, without touching the
engine. The actual MCP server does *not* need to exist — the spec **is** the
`tools/list` contract.

## Files

| File | Purpose |
|---|---|
| `dataset/bin/fetch_metaforge.pl` | Fetches the full MetaForge API live (590 items, 100 quests, 22 ARCs, 5 traders) → `metaforge_*.json`. Works around the buggy CLI. |
| `dataset/bin/build_item_db.pl` | Builds the hybrid DB: wiki (drops + recipes) ∪ MetaForge (stats/value/type). |
| `dataset/tooluse/items.hybrid.json` | **642 items** (union): `{id,name,item_type,rarity,value,weight,ammo_type,stats{},sources[],recipe{},used_in[]}` |
| `dataset/bin/augment_questions.pl` | MiniMax paraphrases the question templates (one batch call) → `paraphrases.json`. |
| `dataset/tooluse/paraphrases.json` | `{intent → [templates + variants]}`, loaded by the spec → question variety. |
| `dataset/bin/gen_tool_training.pl` | **The generic engine.** `--spec FILE [--data FILE] [--out FILE] [--sample N]` |
| `dataset/tooluse/spec.metaforge.pl` | **Example spec** (MetaForge tool surface): 7 tools + generators. |
| `dataset/tooluse/arc-tooluse.jsonl` | Output: **15,716 traces**, OpenAI/ShareGPT chat-with-tools, one conversation per line. |

## Format (OpenAI/ShareGPT tools)

Each line is one conversation with `messages[]` + `tools[]`. Three trace types:

```
# 1) Single-step
user → "How much damage does the Ferro do?"
assistant → tool_calls:[{ get_item_stat, {"id":"ferro","stat":"damage"} }]
tool → {"id":"ferro","stat":"damage","value":40}
assistant → "The Ferro's damage is 40."

# 2) Multi-step (chain): resolve the id first, then query
user → "How much damage does the Anvil do?"
assistant → tool_calls:[{ search_items, {"query":"Anvil"} }]
tool → {"items":[{"id":"anvil-iv",...}]}
assistant → tool_calls:[{ get_item_stat, {"id":"anvil-iv","stat":"damage"} }]
tool → {"value":40}
assistant → "The Anvil does 40 damage."

# 3) Negative: no tool (small talk / out of scope) → answer directly
user → "What's the weather like today?"
assistant → "I can only help with ARC Raiders game data, not the weather."
```

Convertible to axolotl / LLaMA-Factory / unsloth etc.

## Tools in the example spec

`search_items`, `get_item`, `get_item_stat`, `list_items`, `compare_items`,
`get_recipe`, `item_sources` (= "what drops it / where to find it").

Distribution in the output: get_item_stat 5715 · get_item 4696 · item_sources 3752 ·
get_recipe 1272 · compare_items 120 · chain:search+stat 104 · list_items 48 · no_tool 9.

These seven tools are effectively a first, implicit **Semantic Frame** catalogue — see
`.claude/agents/voice-nlu.md`. Making that mapping explicit is the next design step.

## Feeding in a new MCP / new tools

1. Copy the spec file (`spec.<name>.pl`), adapt `tools[]` to the target MCP's
   `tools/list`, write the `generators[]` (each generator: `sub { my $db = shift; ... return @cases }`;
   a case is `{tool,args,result,questions[],answer}` OR multi-step `{steps=>[...],questions,answer}`
   OR negative `{questions,answer}`).
2. `perl dataset/bin/gen_tool_training.pl --spec spec.<name>.pl --out <name>.jsonl`

The engine itself stays unchanged.

## Full pipeline (in order)

```
perl dataset/bin/fetch_metaforge.pl        # live: metaforge_*.json (590 items)
perl dataset/bin/build_item_db.pl          # hybrid: items.hybrid.json (642)
perl dataset/bin/augment_questions.pl      # MiniMax: paraphrases.json (1 call)
perl dataset/bin/gen_tool_training.pl --spec dataset/tooluse/spec.metaforge.pl
```

## Status

- ✅ Full MetaForge data live (590 items) instead of the 50-item cache. The CLI has a
  `category` bug (`Cmd/Items.pm:93`) — we use the library method `items_all` directly.
- ✅ Question variety via MiniMax paraphrasing at template level (8 phrasings per stat).
- ✅ Negative (no-tool) and multi-step (search→stat chain) traces included.

### Open

- **Only 9 negative traces out of 15,716.** Far too few to teach the model when it is
  *not* being addressed — which matters most on Discord voice, where squad chatter runs
  alongside the assistant. This needs to grow by orders of magnitude, including
  out-of-domain uses of in-domain words.
- **4225 traces (27 %) carry "ARC Raiders" in the user question.** Redundant with the
  system prompt and unlike real spoken usage — see `../README.md`.
- **`get_item_stat` is over-represented** (5715 of 15,716). Dedupe/balance before training.
- `sources`/`locations` are not provided by MetaForge → drops come from the wiki (the
  hybrid DB covers this).
- Quests/traders/ARCs are fetched (`metaforge_*.json`) but not yet wired into the spec
  as tools — the next extension (e.g. `list_quests`, `trader_inventory`).
