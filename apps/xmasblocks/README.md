# xmasblocks

My parents have these wooden blocks they bring out every Christmas holidays.
They say "Merry Christmas", and "joyeux noel" if you turn them around.

Scrambling them into something funny is fun. Writing a tool to find the possibilities
ended up being an interesting puzzle due to the high permutation count.

The best ones so far are in [funniest.md](funniest.md). The winner is **MERRY CHAOS TIME**.

The letters on each block are in `blocks.json`. One block got replaced, and its U is now an L,
so they can't quite spell "joyeux noel" anymore.

## Finding phrases

No dependencies, just Python 3.10+.

```bash
# Every phrase of up to 3 words that uses all the blocks
./generate-phrases.py

# Only phrases with a certain word. This is the fun way to use it
./generate-phrases.py --with troll
./generate-phrases.py --with "my horse" --max-words 4

# Allow up to 2 leftover blocks
./generate-phrases.py --with hamster --spare 2
```

Phrases go to `phrase-list.txt`, with the shortest and most common words first. The words
that can be spelled at all go to `formable-words.txt`, which is good for ideas to use in `--with`.

Bad words are filtered out unless you add `--rude`. The filter isn't perfect, so skim
the list before handing it to kids.

### Word lists

These get downloaded to `words/` on the first run, and aren't committed:

- [ENABLE](https://norvig.com/ngrams/enable1.txt): real words, so there's no gibberish
- [Norvig's word counts](https://norvig.com/ngrams/count_1w.txt): how common each word is.
  Only the top 20,000 are used, change that with `--max-rank`
- [LDNOOBW](https://github.com/LDNOOBW/List-of-Dirty-Naughty-Obscene-and-Otherwise-Bad-Words): the bad words

Names and short words are in `extra-words.txt`, add your own there.

### How it's fast

Each set of blocks is stored as an int with one bit per block, so checking if words can share
the blocks is one operation. Words that fit the exact same blocks are searched as one group,
and the ways to fill any leftover set of blocks are only worked out once.

## AI-Powered Phrase Analysis

`ai-parse.py` uses OpenAI's API to rate the first 1000 phrases in `phrase-list.txt` and saves the
100 funniest to `funniest-phrases.json`. I didn't end up using this part but I think it's neat.

```bash
pip install -r requirements.txt
export OPENAI_API_KEY='your-openai-api-key-here'
python ai-parse.py
```
